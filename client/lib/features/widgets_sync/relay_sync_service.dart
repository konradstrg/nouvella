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
    this.keyChangeAlerts = const <PeerTrustEvaluation>[],
  });

  final int fetchedEnvelopes;
  final int decryptedCount;
  final int skippedCount;
  final int prunedExpiredCount;
  final bool widgetUpdated;
  final List<PeerTrustEvaluation> keyChangeAlerts;
}

/// Orchestrates the hardened E2EE widget sync pipeline:
/// 1. Verifies recipient Ed25519-signed prekeys and TOFU trust state before encrypting.
/// 2. Offloads large payloads (> 48 KiB) to private bucket `encrypted-blobs`.
/// 3. Signs & encrypts outgoing envelopes (v2) per recipient device.
/// 4. Fetches incoming envelopes, verifies sender Ed25519 signature, decrypts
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
  /// signatures & TOFU trust, decrypts inline or offloaded blobs, prunes
  /// expired local items, and updates the native home widget.
  Future<SyncReport> syncCircle({
    required String circleId,
    required String localDeviceId,
  }) async {
    final localKeyPair = await _keyManager.getOrCreateDeviceKeyPair();
    final envelopes = await _backend.fetchEncryptedEnvelopes(circleId: circleId);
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

    var decryptedCount = 0;
    var skippedCount = 0;

    for (final envelope in envelopes) {
      if (envelope.recipientDeviceId != null &&
          envelope.recipientDeviceId != localDeviceId) {
        skippedCount++;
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

        await _localStore.save(
          StoredWidgetMessage(
            messageId: envelope.id,
            circleId: envelope.circleId,
            senderDeviceId: envelope.senderDeviceId,
            payload: payload,
            receivedAt: DateTime.now().toUtc(),
            expiresAt: envelope.expiresAt,
          ),
        );
        decryptedCount++;
      } on CryptoException {
        skippedCount++;
      } catch (_) {
        skippedCount++;
      }
    }

    final pruned = await _localStore.pruneExpired();
    final validMessages = await _localStore.listValid();

    var widgetUpdated = false;
    if (validMessages.isNotEmpty) {
      final latest = validMessages.first;
      Uint8List? renderedPng;
      if (latest.payload.pngBytesBase64 != null) {
        renderedPng = base64Decode(latest.payload.pngBytesBase64!);
      } else if (latest.payload.strokeDocumentJson != null) {
        try {
          final doc = DrawingDocument.fromJson(latest.payload.strokeDocumentJson!);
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
      widgetUpdated = true;
    } else if (pruned > 0) {
      await _widgetBridge.clearWidget();
      widgetUpdated = true;
    }

    return SyncReport(
      fetchedEnvelopes: envelopes.length,
      decryptedCount: decryptedCount,
      skippedCount: skippedCount,
      prunedExpiredCount: pruned,
      widgetUpdated: widgetUpdated,
      keyChangeAlerts: keyChangeAlerts,
    );
  }

  Future<List<StoredWidgetMessage>> loadValidLocalMessages() =>
      _localStore.listValid();

  Future<int> pruneExpiredLocalMessages() => _localStore.pruneExpired();
}
