import 'dart:typed_data';

import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/features/auth/auth_models.dart';
import 'package:nouvella/features/circles/circle_models.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:uuid/uuid.dart';

/// Local in-memory [BackendAdapter] used when the app runs with the placeholder
/// demo URL (no live Supabase required) or inside unit/widget tests.
class InMemoryBackendAdapter implements BackendAdapter {
  InMemoryBackendAdapter({
    ServerConfig? serverConfig,
    Uuid? uuid,
  })  : _serverConfig = serverConfig ?? ServerConfig.defaults(),
        _uuid = uuid ?? const Uuid();

  final ServerConfig _serverConfig;
  final Uuid _uuid;

  AuthSession? _session;
  final Map<String, DeviceRegistration> _devices = <String, DeviceRegistration>{};
  final Map<String, PublicKeyBundle> _keyBundles = <String, PublicKeyBundle>{};
  final List<Circle> _circles = <Circle>[];
  final List<EncryptedEnvelope> _envelopes = <EncryptedEnvelope>[];
  final Map<String, Uint8List> _blobs = <String, Uint8List>{};

  @override
  ServerConfig get serverConfig => _serverConfig;

  @override
  Future<BackendHealthResult> testConnection(ServerConfig config) async {
    final err = ServerConfig.validate(
      serverUrl: config.serverUrl,
      anonKey: config.anonKey,
    );
    if (err != null) {
      return BackendHealthResult(reachable: false, message: err);
    }
    return const BackendHealthResult(
      reachable: true,
      message: 'Lokaler Demo-Modus aktiv (kein Remote-Server kontaktiert).',
      latencyMs: 1,
    );
  }

  @override
  Future<AuthSession> signInAnonymously({String? pseudonym}) async {
    _session ??= AuthSession(
      userId: _uuid.v4(),
      isAnonymous: true,
      pseudonym: pseudonym ?? 'Demo-Gerät',
    );
    return _session!;
  }

  @override
  Future<void> registerDevice(DeviceRegistration registration) async {
    _devices[registration.id] = registration;
  }

  @override
  Future<void> publishKeyBundle(PublicKeyBundle bundle) async {
    _keyBundles[bundle.deviceId] = bundle;
  }

  @override
  Future<List<PublicKeyBundle>> fetchCircleKeyBundles(String circleId) async {
    final circle = _circles.where((c) => c.id == circleId).firstOrNull;
    if (circle == null) return const <PublicKeyBundle>[];
    final memberUserIds = circle.members.map((m) => m.userId).toSet();
    return _keyBundles.values
        .where((b) => memberUserIds.contains(b.userId))
        .toList(growable: false);
  }

  @override
  Future<Circle> createCircle({required String localName}) async {
    final session = await signInAnonymously();
    final now = DateTime.now().toUtc();
    final id = _uuid.v4();
    final circle = Circle(
      id: id,
      createdBy: session.userId,
      createdAt: now,
      localName: localName,
      members: <CircleMember>[
        CircleMember(
          circleId: id,
          userId: session.userId,
          role: CircleRole.owner,
          joinedAt: now,
          localNickname: 'Ich (Lokal)',
        ),
      ],
    );
    _circles.insert(0, circle);
    return circle;
  }

  @override
  Future<List<Circle>> listCircles() async => List<Circle>.unmodifiable(_circles);

  @override
  Future<void> sendEncryptedEnvelope(EncryptedEnvelope envelope) async {
    _envelopes.insert(0, envelope);
  }

  @override
  Future<List<EncryptedEnvelope>> fetchEncryptedEnvelopes({
    required String circleId,
    DateTime? since,
    int limit = 20,
  }) async {
    final now = DateTime.now().toUtc();
    return _envelopes
        .where((e) => e.circleId == circleId)
        .where((e) => !e.isExpiredAt(now))
        .where((e) => since == null || e.createdAt.isAfter(since))
        .take(limit)
        .toList(growable: false);
  }

  @override
  Future<String> uploadEncryptedBlob({
    required String circleId,
    required String messageId,
    required Uint8List encryptedBytes,
  }) async {
    final path = '$circleId/$messageId.bin';
    _blobs[path] = encryptedBytes;
    return path;
  }

  @override
  Future<Uint8List> downloadEncryptedBlob(String storagePath) async {
    final bytes = _blobs[storagePath];
    if (bytes == null) {
      throw StateError('Blob nicht gefunden: $storagePath');
    }
    return bytes;
  }

  @override
  Future<void> triggerPushNotify({
    required String circleId,
    required String messageId,
    required String senderDeviceId,
  }) async {
    // No-op in local demo mode.
  }

  @override
  Future<void> dispose() async {}
}
