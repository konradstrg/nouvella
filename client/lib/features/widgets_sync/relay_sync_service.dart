import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:nouvella/features/canvas/canvas_export.dart';
import 'package:nouvella/features/canvas/stroke_models.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/e2ee/peer_trust_store.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';
import 'package:uuid/uuid.dart';

/// Summary returned by [RelaySyncService.syncCircle].
class SyncReport {
  const SyncReport({
    required this.fetchedEnvelopes,
    required this.decryptedCount,
    required this.skippedCount,
    required this.prunedExpiredCount,
    required this.widgetUpdated,
    this.alreadySyncedCount = 0,
    this.keyChangeAlerts = const <PeerTrustEvaluation>[],
  });

  final int fetchedEnvelopes;
  final int decryptedCount;
  final int alreadySyncedCount;
  final int skippedCount;
  final int prunedExpiredCount;
  final bool widgetUpdated;
  final List<PeerTrustEvaluation> keyChangeAlerts;
}

/// Orchestrates the hardened E2EE widget sync pipeline:
/// 1. Verifies recipient Ed25519-signed prekeys and TOFU trust state before encrypting.
/// 2. Offloads large payloads (> 48 KiB) to private bucket `encrypted-blobs`.
/// 3. Signs & encrypts outgoing envelopes (v2) per recipient device.
/// 4. Incrementally fetches incoming envelopes (deduplicated against local store
///    and serialized per circle), verifies sender Ed25519 signatures, decrypts
///    inline or offloaded blobs, prunes expired TTLs, and updates the home widget.
class RelaySyncService {
  RelaySyncService({
    required this._backend,
    required this._keyManager,
    required this._cipherService,
    required this._localStore,
    required this._widgetBridge,
    PeerTrustStore? peerTrustStore,
    CanvasExporter? canvasExporter,
    Uuid? uuid,
    this.blobOffloadThresholdBytes = 48 * 1024,
  })  : _peerTrustStore = peerTrustStore ?? InMemoryPeerTrustStore(),
        _canvasExporter = canvasExporter ?? const CanvasExporter(),
        _uuid = uuid ?? const Uuid();

  final BackendAdapter _backend;
  final KeyManager _keyManager;
  final CipherService _cipherService;
  final LocalWidgetStore _localStore;
  final HomeWidgetBridge _widgetBridge;
  final PeerTrustStore _peerTrustStore;
  final CanvasExporter _canvasExporter;
  final Uuid _uuid;

  /// Payloads larger than this byte threshold are encrypted symmetrically and
  /// uploaded to private storage bucket `encrypted-blobs`.
  final int blobOffloadThresholdBytes;

  final Map<String, DateTime> _lastSyncedAtByCircle = <String, DateTime>{};
  final Map<String, Future<SyncReport>> _inFlightSyncs =
      <String, Future<SyncReport>>{};
  final Set<String> _pendingResyncCircles = <String>{};
  final Set<String> _pendingForceFullSync = <String>{};
  String? _lastPublishedWidgetMessageId;

  /// Clears incremental sync watermarks (e.g. after approving a peer key change).
  void resetSyncCursor([String? circleId]) {
    if (circleId == null) {
      _lastSyncedAtByCircle.clear();
    } else {
      _lastSyncedAtByCircle.remove(circleId);
    }
  }

  /// Encrypts [payload] for every verified & trusted device key bundle in
  /// [circleId] and uploads the resulting v2 signed envelopes to the relay.
  ///
  /// Throws [UntrustedPeerKeyException] if any peer device's identity key
  /// changed unexpectedly (caller should surface the alert so the user can
  /// verify fingerprints out-of-band before approving).
  Future<int> sendSketchToCircle({
    required String circleId,
    required String senderDeviceId,
    required DecryptedPayload payload,
    Duration ttl = const Duration(days: 7),
    List<PeerTrustEvaluation>? outKeyChanges,
  }) async {
    final senderKeyPair = await _keyManager.getOrCreateDeviceKeyPair();
    final keyBundles = await _backend.fetchCircleKeyBundles(circleId);
    if (keyBundles.isEmpty) {
      throw StateError('Keine Empfänger-Key-Bundles für Kreis $circleId gefunden.');
    }

    // 1. Verify prekey signatures and TOFU trust before encrypting anything
    final trustedBundles = <PublicKeyBundle>[];
    final changedKeys = <PeerTrustEvaluation>[];

    for (final bundle in keyBundles) {
      final isOwnDevice = bundle.deviceId == senderDeviceId;
      final validSig = await _keyManager.verifyPublicKeyBundle(bundle);
      if (!validSig) {
        throw SignatureVerificationException(
          'Prekey-Signatur für Gerät ${bundle.deviceId} fehlt oder ist ungültig.',
        );
      }

      if (isOwnDevice) {
        if (bundle.identityPublicKeyBase64 !=
            senderKeyPair.identityPublicKeyBase64) {
          throw const SignatureVerificationException(
            'Eigenes Key-Bundle auf dem Relay stimmt nicht mit dem lokalen Identitätsschlüssel überein.',
          );
        }
      } else {
        final trust = await _peerTrustStore.evaluateAndPin(bundle);
        if (!trust.isTrusted) {
          changedKeys.add(trust);
          continue;
        }
      }

      trustedBundles.add(bundle);
    }

    if (changedKeys.isNotEmpty) {
      outKeyChanges?.addAll(changedKeys);
      throw UntrustedPeerKeyException(
        'Identitätsschlüssel von ${changedKeys.length} Gerät(en) hat sich geändert. '
        'Bitte prüfe den Fingerprint im Tab „Kreise“ vor dem Senden.',
      );
    }

    // 2. Optionally offload large payloads to private `encrypted-blobs` bucket
    final rawPayloadBytes = payload.toUtf8Bytes();
    DecryptedPayload envelopePayload = payload;
    String? sharedStoragePath;

    if (rawPayloadBytes.length > blobOffloadThresholdBytes) {
      final blobMessageId = _uuid.v4();
      final storagePath = '$circleId/$blobMessageId.bin';
      final encryptedBlob = await _cipherService.encryptBlob(
        plaintextBytes: rawPayloadBytes,
        circleId: circleId,
        storagePath: storagePath,
      );
      await _backend.uploadEncryptedBlob(
        circleId: circleId,
        messageId: blobMessageId,
        encryptedBytes: encryptedBlob.ciphertextBytes,
      );
      sharedStoragePath = storagePath;
      envelopePayload = DecryptedPayload(
        type: SketchPayloadType.blobPointer,
        createdAt: payload.createdAt,
        blobReference: encryptedBlob.reference,
      );
    }

    // 3. Encrypt & sign one envelope per trusted recipient device
    var sentCount = 0;
    String? lastMessageId;

    for (final bundle in trustedBundles) {
      final envelope = await _cipherService.encryptEnvelope(
        payload: envelopePayload,
        circleId: circleId,
        senderDeviceId: senderDeviceId,
        recipientDeviceId: bundle.deviceId,
        recipientPublicKeyBase64: bundle.signedPreKeyBase64,
        senderKeyPair: senderKeyPair,
        storagePath: sharedStoragePath,
        ttl: ttl,
      );
      await _backend.sendEncryptedEnvelope(envelope);
      lastMessageId = envelope.id;
      sentCount++;
    }

    if (lastMessageId != null) {
      try {
        await _backend.triggerPushNotify(
          circleId: circleId,
          messageId: lastMessageId,
          senderDeviceId: senderDeviceId,
        );
      } catch (_) {
        // Push fanout is best-effort; envelopes are already durably queued on relay.
      }
    }

    return sentCount;
  }

  /// Fetches encrypted envelopes for [circleId], verifies sender Ed25519
  /// signatures & TOFU trust, skips already stored messages, decrypts inline
  /// or offloaded blobs, prunes expired local items, and optionally updates
  /// the native home widget.
  ///
  /// Concurrent calls for the same [circleId] are serialized and coalesced so
  /// rapid realtime bursts cannot race on decryption or local file persistence.
  Future<SyncReport> syncCircle({
    required String circleId,
    required String localDeviceId,
    bool forceFullSync = false,
    bool updateWidget = true,
  }) {
    final existing = _inFlightSyncs[circleId];
    if (existing != null) {
      _pendingResyncCircles.add(circleId);
      if (forceFullSync) {
        _pendingForceFullSync.add(circleId);
      }
      return existing.then((report) {
        final active = _inFlightSyncs[circleId];
        if (active != null) {
          return active;
        }
        if (_pendingResyncCircles.remove(circleId)) {
          final force = _pendingForceFullSync.remove(circleId);
          return syncCircle(
            circleId: circleId,
            localDeviceId: localDeviceId,
            forceFullSync: force,
            updateWidget: updateWidget,
          );
        }
        return report;
      });
    }

    Future<SyncReport> execute() async {
      try {
        return await _runSyncCircle(
          circleId: circleId,
          localDeviceId: localDeviceId,
          forceFullSync: forceFullSync,
          updateWidget: updateWidget,
        );
      } finally {
        _inFlightSyncs.remove(circleId);
      }
    }

    final future = execute();
    _inFlightSyncs[circleId] = future;
    return future;
  }

  Future<SyncReport> _runSyncCircle({
    required String circleId,
    required String localDeviceId,
    required bool forceFullSync,
    required bool updateWidget,
  }) async {
    final localKeyPair = await _keyManager.getOrCreateDeviceKeyPair();
    final sinceCursor = forceFullSync ? null : _lastSyncedAtByCircle[circleId];
    final envelopes = await _backend.fetchEncryptedEnvelopes(
      circleId: circleId,
      since: sinceCursor,
    );
    final bundles = await _backend.fetchCircleKeyBundles(circleId);

    final keyChangeAlerts = <PeerTrustEvaluation>[];
    final trustedIdentityByDevice = <String, String>{
      // Always trust our own local Ed25519 identity key for self-sent copies
      localDeviceId: localKeyPair.identityPublicKeyBase64,
    };

    for (final bundle in bundles) {
      if (bundle.deviceId == localDeviceId) {
        continue;
      }

      final sigOk = await _keyManager.verifyPublicKeyBundle(bundle);
      if (!sigOk) {
        continue;
      }

      final evaluation = await _peerTrustStore.evaluateAndPin(bundle);
      if (!evaluation.isTrusted) {
        keyChangeAlerts.add(evaluation);
        continue;
      }
      trustedIdentityByDevice[bundle.deviceId] = bundle.identityPublicKeyBase64;
    }

    final newlyDecrypted = <StoredWidgetMessage>[];
    var alreadySyncedCount = 0;
    var skippedCount = 0;
    DateTime? latestEnvelopeCreatedAt;

    for (final envelope in envelopes) {
      if (latestEnvelopeCreatedAt == null ||
          envelope.createdAt.isAfter(latestEnvelopeCreatedAt)) {
        latestEnvelopeCreatedAt = envelope.createdAt;
      }

      if (envelope.recipientDeviceId != null &&
          envelope.recipientDeviceId != localDeviceId) {
        skippedCount++;
        continue;
      }

      // Skip already decrypted & persisted envelopes without re-downloading blobs
      if (await _localStore.contains(envelope.id)) {
        alreadySyncedCount++;
        continue;
      }

      // Require a verified & TOFU-trusted identity key for every sender device
      // (rejects unknown devices, unsigned/invalid bundles, and unapproved key changes).
      final expectedSenderIdentity =
          trustedIdentityByDevice[envelope.senderDeviceId];
      if (expectedSenderIdentity == null) {
        skippedCount++;
        continue;
      }

      try {
        var payload = await _cipherService.decryptEnvelope(
          envelope: envelope,
          recipientKeyPair: localKeyPair,
          expectedSenderIdentityPublicKeyBase64: expectedSenderIdentity,
        );

        // Resolve offloaded encrypted blob if present
        if (payload.type == SketchPayloadType.blobPointer) {
          final blobRef = payload.blobReference;
          if (blobRef == null ||
              envelope.storagePath == null ||
              blobRef.storagePath != envelope.storagePath ||
              !blobRef.storagePath.startsWith('${envelope.circleId}/')) {
            throw const EnvelopeFormatException(
              'Blob-Referenz stimmt nicht mit dem signierten Envelope-Pfad überein.',
            );
          }
          final blobBytes = await _backend.downloadEncryptedBlob(
            blobRef.storagePath,
          );
          final clearBlobBytes = await _cipherService.decryptBlob(
            ciphertextBytes: blobBytes,
            reference: blobRef,
            circleId: envelope.circleId,
          );
          payload = DecryptedPayload.fromUtf8Bytes(clearBlobBytes);
          if (payload.type == SketchPayloadType.blobPointer) {
            throw const EnvelopeFormatException(
              'Verschachtelte Blob-Referenzen sind nicht erlaubt.',
            );
          }
        }

        newlyDecrypted.add(
          StoredWidgetMessage(
            messageId: envelope.id,
            circleId: envelope.circleId,
            senderDeviceId: envelope.senderDeviceId,
            payload: payload,
            receivedAt: DateTime.now().toUtc(),
            expiresAt: envelope.expiresAt,
          ),
        );
      } on CryptoException {
        skippedCount++;
      } catch (_) {
        skippedCount++;
      }
    }

    if (newlyDecrypted.isNotEmpty) {
      await _localStore.saveAll(newlyDecrypted);
    }

    // Advance incremental watermark only when no messages are waiting on
    // unapproved key changes or unknown bundles (minus a 1s overlap window so
    // same-timestamp inserts are never missed; dedup handles overlap).
    if (latestEnvelopeCreatedAt != null &&
        skippedCount == 0 &&
        keyChangeAlerts.isEmpty) {
      _lastSyncedAtByCircle[circleId] =
          latestEnvelopeCreatedAt.subtract(const Duration(seconds: 1));
    }

    final pruned = await _localStore.pruneExpired();
    var widgetUpdated = false;
    if (updateWidget) {
      widgetUpdated = await refreshWidgetFromStore(clearIfEmpty: pruned > 0);
    }

    return SyncReport(
      fetchedEnvelopes: envelopes.length,
      decryptedCount: newlyDecrypted.length,
      alreadySyncedCount: alreadySyncedCount,
      skippedCount: skippedCount,
      prunedExpiredCount: pruned,
      widgetUpdated: widgetUpdated,
      keyChangeAlerts: keyChangeAlerts,
    );
  }

  /// Publishes the latest valid locally stored sketch to the native home-screen
  /// widget, skipping redundant renders/IPC when the latest message has not
  /// changed. Returns `true` if the native widget was updated or cleared.
  Future<bool> refreshWidgetFromStore({bool clearIfEmpty = false}) async {
    final validMessages = await _localStore.listValid();

    if (validMessages.isNotEmpty) {
      final latest = validMessages.first;
      if (_lastPublishedWidgetMessageId == latest.messageId) {
        return false;
      }

      Uint8List? renderedPng;
      if (latest.payload.pngBytesBase64 != null) {
        renderedPng = base64Decode(latest.payload.pngBytesBase64!);
      } else if (latest.payload.strokeDocumentJson != null) {
        try {
          final doc = DrawingDocument.fromJson(
            latest.payload.strokeDocumentJson!,
          );
          renderedPng = await _canvasExporter.renderToPngBytes(doc);
        } catch (_) {
          // Headless test environments without rasterizer may skip PNG rendering.
        }
      }

      await _widgetBridge.publishWidgetSnapshot(
        WidgetDisplayPayload(
          messageId: latest.messageId,
          circleId: latest.circleId,
          caption: latest.payload.caption ?? 'Neue verschlüsselte Skizze',
          updatedAtIso: latest.payload.createdAt.toIso8601String(),
          imageBytes: renderedPng,
        ),
      );
      _lastPublishedWidgetMessageId = latest.messageId;
      return true;
    }

    if (clearIfEmpty || _lastPublishedWidgetMessageId != null) {
      await _widgetBridge.clearWidget();
      _lastPublishedWidgetMessageId = null;
      return true;
    }

    return false;
  }

  Future<List<StoredWidgetMessage>> loadValidLocalMessages() =>
      _localStore.listValid();

  Future<int> pruneExpiredLocalMessages() => _localStore.pruneExpired();
}
