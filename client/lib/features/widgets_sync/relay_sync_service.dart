import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:nouvella/features/canvas/canvas_export.dart';
import 'package:nouvella/features/canvas/stroke_models.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/circle_key_store.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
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
  });

  final int fetchedEnvelopes;
  final int decryptedCount;
  final int alreadySyncedCount;
  final int skippedCount;
  final int prunedExpiredCount;
  final bool widgetUpdated;
}

/// Orchestrates the lightweight circle-key E2EE widget sync pipeline:
/// 1. Encrypts outgoing payloads with the circle's shared AES-256-GCM key
///    (producing a single envelope per message, never N copies per device).
/// 2. Optionally offloads large payloads (> 48 KiB) to private bucket `encrypted-blobs`.
/// 3. Incrementally fetches incoming envelopes (deduplicated against local store
///    and serialized per circle), decrypts inline or offloaded blobs, prunes
///    expired TTLs, and updates the native home widget.
class RelaySyncService {
  RelaySyncService({
    required this._backend,
    required this._circleKeyStore,
    required this._cipherService,
    required this._localStore,
    required this._widgetBridge,
    CanvasExporter? canvasExporter,
    Uuid? uuid,
    this.blobOffloadThresholdBytes = 48 * 1024,
  })  : _canvasExporter = canvasExporter ?? const CanvasExporter(),
        _uuid = uuid ?? const Uuid();

  final BackendAdapter _backend;
  final CircleKeyStore _circleKeyStore;
  final CipherService _cipherService;
  final LocalWidgetStore _localStore;
  final HomeWidgetBridge _widgetBridge;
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

  void resetSyncCursor([String? circleId]) {
    if (circleId == null) {
      _lastSyncedAtByCircle.clear();
    } else {
      _lastSyncedAtByCircle.remove(circleId);
    }
  }

  /// Encrypts [payload] with [circleId]'s shared AES-256-GCM key and uploads
  /// one encrypted envelope to the relay.
  Future<EncryptedEnvelope> sendSketchToCircle({
    required String circleId,
    required String senderDeviceId,
    required DecryptedPayload payload,
    Duration ttl = const Duration(days: 7),
  }) async {
    final circleKey = await _circleKeyStore.getOrCreateKey(circleId);

    // Optionally offload large payloads to private `encrypted-blobs` bucket
    final rawPayloadBytes = payload.toUtf8Bytes();
    DecryptedPayload envelopePayload = payload;
    String? storagePath;

    if (rawPayloadBytes.length > blobOffloadThresholdBytes) {
      final blobMessageId = _uuid.v4();
      final candidatePath = '$circleId/$blobMessageId.bin';
      final encryptedBlob = await _cipherService.encryptBlob(
        plaintextBytes: rawPayloadBytes,
        circleId: circleId,
        storagePath: candidatePath,
      );
      await _backend.uploadEncryptedBlob(
        circleId: circleId,
        messageId: blobMessageId,
        encryptedBytes: encryptedBlob.ciphertextBytes,
      );
      storagePath = candidatePath;
      envelopePayload = DecryptedPayload(
        type: SketchPayloadType.blobPointer,
        createdAt: payload.createdAt,
        blobReference: encryptedBlob.reference,
      );
    }

    final envelope = await _cipherService.encryptEnvelope(
      payload: envelopePayload,
      circleId: circleId,
      senderDeviceId: senderDeviceId,
      circleKeyBytes: circleKey,
      storagePath: storagePath,
      ttl: ttl,
    );
    await _backend.sendEncryptedEnvelope(envelope);

    try {
      await _backend.triggerPushNotify(
        circleId: circleId,
        messageId: envelope.id,
        senderDeviceId: senderDeviceId,
      );
    } catch (_) {
      // Push fanout is best-effort; envelope is already durably queued on relay.
    }

    return envelope;
  }

  /// Incrementally fetches encrypted envelopes for [circleId], skips already
  /// stored messages, decrypts inline or offloaded blobs using the circle's
  /// shared AES-256-GCM key, prunes expired local items, and optionally updates
  /// the native home widget.
  Future<SyncReport> syncCircle({
    required String circleId,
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
    required bool forceFullSync,
    required bool updateWidget,
  }) async {
    final sinceCursor = forceFullSync ? null : _lastSyncedAtByCircle[circleId];
    final envelopes = await _backend.fetchEncryptedEnvelopes(
      circleId: circleId,
      since: sinceCursor,
    );
    final circleKey = await _circleKeyStore.getKey(circleId);

    final newlyDecrypted = <StoredWidgetMessage>[];
    var alreadySyncedCount = 0;
    var skippedCount = 0;
    DateTime? latestEnvelopeCreatedAt;

    if (circleKey == null) {
      skippedCount = envelopes.length;
    } else {
      for (final envelope in envelopes) {
        if (latestEnvelopeCreatedAt == null ||
            envelope.createdAt.isAfter(latestEnvelopeCreatedAt)) {
          latestEnvelopeCreatedAt = envelope.createdAt;
        }

        if (await _localStore.contains(envelope.id)) {
          alreadySyncedCount++;
          continue;
        }

        try {
          var payload = await _cipherService.decryptEnvelope(
            envelope: envelope,
            circleKeyBytes: circleKey,
          );

          if (payload.type == SketchPayloadType.blobPointer) {
            final blobRef = payload.blobReference;
            if (blobRef == null ||
                envelope.storagePath == null ||
                blobRef.storagePath != envelope.storagePath ||
                !blobRef.storagePath.startsWith('${envelope.circleId}/')) {
              throw const EnvelopeFormatException(
                'Blob-Referenz stimmt nicht mit dem Envelope-Pfad überein.',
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
    }

    if (newlyDecrypted.isNotEmpty) {
      await _localStore.saveAll(newlyDecrypted);
    }

    if (latestEnvelopeCreatedAt != null && skippedCount == 0) {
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
