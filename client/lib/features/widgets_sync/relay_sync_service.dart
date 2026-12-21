import 'dart:convert';
import 'dart:typed_data';

import 'package:nouvella/features/canvas/canvas_export.dart';
import 'package:nouvella/features/canvas/stroke_models.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';

/// Summary returned by [RelaySyncService.syncCircle].
class SyncReport {
  const SyncReport({
    required this.fetchedEnvelopes,
    required this.decryptedCount,
    required this.skippedCount,
    required this.prunedExpiredCount,
    required this.widgetUpdated,
  });

  final int fetchedEnvelopes;
  final int decryptedCount;
  final int skippedCount;
  final int prunedExpiredCount;
  final bool widgetUpdated;
}

/// Orchestrates the E2EE widget sync pipeline:
/// 1. Encrypts outgoing sketches per recipient device public key and uploads to relay.
/// 2. Fetches incoming encrypted envelopes for a circle.
/// 3. Decrypts envelopes locally with the device's private key.
/// 4. Stores decrypted messages locally, prunes expired TTL items, and triggers
///    [HomeWidgetBridge] to refresh the native home-screen widget.
class RelaySyncService {
  RelaySyncService({
    required this._backend,
    required this._keyManager,
    required this._cipherService,
    required this._localStore,
    required this._widgetBridge,
    CanvasExporter? canvasExporter,
  }) : _canvasExporter = canvasExporter ?? const CanvasExporter();

  final BackendAdapter _backend;
  final KeyManager _keyManager;
  final CipherService _cipherService;
  final LocalWidgetStore _localStore;
  final HomeWidgetBridge _widgetBridge;
  final CanvasExporter _canvasExporter;

  /// Encrypts [payload] for every device key bundle in [circleId] and uploads
  /// the resulting envelopes to the relay backend.
  Future<int> sendSketchToCircle({
    required String circleId,
    required String senderDeviceId,
    required DecryptedPayload payload,
    Duration ttl = const Duration(days: 7),
  }) async {
    final keyBundles = await _backend.fetchCircleKeyBundles(circleId);
    if (keyBundles.isEmpty) {
      throw StateError('Keine Empfänger-Key-Bundles für Kreis $circleId gefunden.');
    }

    var sentCount = 0;
    String? lastMessageId;

    for (final bundle in keyBundles) {
      final envelope = await _cipherService.encryptEnvelope(
        payload: payload,
        circleId: circleId,
        senderDeviceId: senderDeviceId,
        recipientDeviceId: bundle.deviceId,
        recipientPublicKeyBase64: bundle.signedPreKeyBase64,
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

  /// Fetches encrypted envelopes for [circleId], decrypts those addressed to
  /// this device, prunes expired local items, and updates the native home widget.
  Future<SyncReport> syncCircle({
    required String circleId,
    required String localDeviceId,
  }) async {
    final localKeyPair = await _keyManager.getOrCreateDeviceKeyPair();
    final envelopes = await _backend.fetchEncryptedEnvelopes(circleId: circleId);

    var decryptedCount = 0;
    var skippedCount = 0;

    for (final envelope in envelopes) {
      if (envelope.recipientDeviceId != null &&
          envelope.recipientDeviceId != localDeviceId) {
        skippedCount++;
        continue;
      }

      try {
        final payload = await _cipherService.decryptEnvelope(
          envelope: envelope,
          recipientKeyPair: localKeyPair,
        );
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
    );
  }

  Future<List<StoredWidgetMessage>> loadValidLocalMessages() =>
      _localStore.listValid();

  Future<int> pruneExpiredLocalMessages() => _localStore.pruneExpired();
}
