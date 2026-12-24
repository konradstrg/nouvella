import 'dart:typed_data';

import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/features/auth/auth_models.dart';
import 'package:nouvella/features/circles/circle_models.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';

/// Result of testing connectivity against a configured backend instance.
class BackendHealthResult {
  const BackendHealthResult({
    required this.reachable,
    required this.message,
    this.latencyMs,
  });

  final bool reachable;
  final String message;
  final int? latencyMs;
}

/// Abstract relay backend contract.
///
/// Decouples the Flutter client from Supabase so the app can run against:
/// - Default community Supabase instance
/// - Self-hosted Supabase instance (custom URL + anon key)
/// - In-memory adapter for offline tests & local UI demos
/// - Future alternative relays (e.g. PocketBase / custom Rust relay)
abstract class BackendAdapter {
  ServerConfig get serverConfig;

  Future<BackendHealthResult> testConnection(ServerConfig config);

  Future<AuthSession> signInAnonymously({String? pseudonym});

  Future<void> registerDevice(DeviceRegistration registration);

  Future<void> publishKeyBundle(PublicKeyBundle bundle);

  Future<List<PublicKeyBundle>> fetchCircleKeyBundles(String circleId);

  Future<Circle> createCircle({required String localName});

  Future<List<Circle>> listCircles();

  /// Removes the currently signed-in user from [circleId].
  Future<void> leaveCircle(String circleId);

  /// Permanently deletes [circleId] (owner-only on server).
  Future<void> deleteCircle(String circleId);

  /// Creates a short-lived invite for [circleId] (owner-only on server).
  Future<CircleInvite> createCircleInvite({
    required String circleId,
    int ttlHours = 24,
    int maxUses = 5,
  });

  /// Joins a circle using a plaintext invite [code] (hashed locally before RPC).
  /// Returns the joined `circleId`.
  Future<String> joinCircleByInvite(String code);

  Future<void> sendEncryptedEnvelope(EncryptedEnvelope envelope);

  Future<List<EncryptedEnvelope>> fetchEncryptedEnvelopes({
    required String circleId,
    DateTime? since,
    int limit = 20,
  });

  /// Subscribes to realtime notifications when a new encrypted envelope is
  /// inserted for [circleId]. Emits the new message ID (or empty string).
  Stream<String> subscribeToCircleMessages(String circleId);

  /// Uploads an encrypted binary blob to private storage path `<circleId>/<messageId>.bin`.
  Future<String> uploadEncryptedBlob({
    required String circleId,
    required String messageId,
    required Uint8List encryptedBytes,
  });

  /// Downloads an encrypted binary blob from private storage.
  Future<Uint8List> downloadEncryptedBlob(String storagePath);

  /// Triggers content-free push notification fanout via Edge Function `push-notify`.
  Future<void> triggerPushNotify({
    required String circleId,
    required String messageId,
    required String senderDeviceId,
  });

  Future<void> dispose();
}
