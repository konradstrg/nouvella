import 'dart:async';
import 'dart:typed_data';

import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/features/auth/auth_models.dart';
import 'package:nouvella/features/circles/circle_models.dart';
import 'package:nouvella/features/circles/invite_code_helper.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:uuid/uuid.dart';

class _StoredInvite {
  _StoredInvite({
    required this.inviteId,
    required this.circleId,
    required this.expiresAt,
    required this.maxUses,
  });

  final String inviteId;
  final String circleId;
  final DateTime expiresAt;
  final int maxUses;
  int usesCount = 0;
}

/// Local in-memory [BackendAdapter] for unit/widget tests and optional
/// offline preview without a remote Supabase instance.
class InMemoryBackendAdapter implements BackendAdapter {
  InMemoryBackendAdapter({
    ServerConfig? serverConfig,
    Uuid? uuid,
  })  : _serverConfig = serverConfig ??
            const ServerConfig(
              serverUrl: 'http://127.0.0.1:54321',
              anonKey: 'offline-local-preview-key',
              isCustom: false,
            ),
        _uuid = uuid ?? const Uuid();

  final ServerConfig _serverConfig;
  final Uuid _uuid;

  AuthSession? _session;
  final Map<String, DeviceRegistration> _devices =
      <String, DeviceRegistration>{};
  final Map<String, PublicKeyBundle> _keyBundles = <String, PublicKeyBundle>{};
  final List<Circle> _circles = <Circle>[];
  final Map<String, _StoredInvite> _invitesByHash = <String, _StoredInvite>{};
  final List<EncryptedEnvelope> _envelopes = <EncryptedEnvelope>[];
  final Map<String, Uint8List> _blobs = <String, Uint8List>{};
  final Map<String, StreamController<String>> _circleStreams =
      <String, StreamController<String>>{};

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
      message: 'Lokaler Offline-Testmodus aktiv.',
      latencyMs: 1,
    );
  }

  @override
  Future<AuthSession> signInAnonymously({String? pseudonym}) async {
    _session ??= AuthSession(
      userId: _uuid.v4(),
      isAnonymous: true,
      pseudonym: pseudonym ?? 'Lokales Gerät',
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
  Future<void> leaveCircle(String circleId) async {
    final session = await signInAnonymously();
    final idx = _circles.indexWhere((c) => c.id == circleId);
    if (idx == -1) return;
    final circle = _circles[idx];
    final remaining = circle.members
        .where((m) => m.userId != session.userId)
        .toList(growable: false);
    if (remaining.isEmpty) {
      _circles.removeAt(idx);
    } else {
      _circles[idx] = circle.copyWith(members: remaining);
    }
  }

  @override
  Future<void> deleteCircle(String circleId) async {
    final session = await signInAnonymously();
    final idx = _circles.indexWhere((c) => c.id == circleId);
    if (idx == -1) return;
    if (_circles[idx].createdBy != session.userId) {
      throw StateError('Nur der Kreis-Ersteller darf diesen Kreis löschen.');
    }
    _circles.removeAt(idx);
    _envelopes.removeWhere((e) => e.circleId == circleId);
    _invitesByHash.removeWhere((_, inv) => inv.circleId == circleId);
  }

  @override
  Future<CircleInvite> createCircleInvite({
    required String circleId,
    int ttlHours = 24,
    int maxUses = 5,
  }) async {
    final code = InviteCodeHelper.generateCode();
    final hash = await InviteCodeHelper.hashCodeForServer(code);
    final inviteId = _uuid.v4();
    final expiresAt = DateTime.now().toUtc().add(Duration(hours: ttlHours));
    _invitesByHash[hash] = _StoredInvite(
      inviteId: inviteId,
      circleId: circleId,
      expiresAt: expiresAt,
      maxUses: maxUses,
    );
    return CircleInvite(
      inviteId: inviteId,
      circleId: circleId,
      code: code,
      expiresAt: expiresAt,
      maxUses: maxUses,
    );
  }

  @override
  Future<String> joinCircleByInvite(String code) async {
    final hash = await InviteCodeHelper.hashCodeForServer(code);
    final stored = _invitesByHash[hash];
    if (stored == null) {
      throw StateError('Einladungscode ungültig oder abgelaufen.');
    }
    if (!stored.expiresAt.isAfter(DateTime.now().toUtc())) {
      throw StateError('Einladungscode abgelaufen.');
    }
    if (stored.usesCount >= stored.maxUses) {
      throw StateError('Maximale Nutzungen des Einladungscodes erreicht.');
    }

    final session = await signInAnonymously();
    final idx = _circles.indexWhere((c) => c.id == stored.circleId);
    if (idx != -1) {
      final circle = _circles[idx];
      final alreadyMember =
          circle.members.any((m) => m.userId == session.userId);
      if (!alreadyMember) {
        _circles[idx] = circle.copyWith(
          members: <CircleMember>[
            ...circle.members,
            CircleMember(
              circleId: circle.id,
              userId: session.userId,
              role: CircleRole.member,
              joinedAt: DateTime.now().toUtc(),
            ),
          ],
        );
        stored.usesCount++;
      }
    }
    return stored.circleId;
  }

  @override
  Future<void> sendEncryptedEnvelope(EncryptedEnvelope envelope) async {
    _envelopes.insert(0, envelope);
    final controller = _circleStreams[envelope.circleId];
    if (controller != null && !controller.isClosed) {
      controller.add(envelope.id);
    }
  }

  @override
  Stream<String> subscribeToCircleMessages(String circleId) {
    final controller = _circleStreams.putIfAbsent(
      circleId,
      () => StreamController<String>.broadcast(),
    );
    return controller.stream;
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
  }) async {}

  @override
  Future<void> dispose() async {
    for (final controller in _circleStreams.values) {
      await controller.close();
    }
    _circleStreams.clear();
  }
}
