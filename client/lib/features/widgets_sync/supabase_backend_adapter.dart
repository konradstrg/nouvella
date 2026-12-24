import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/core/utils/format_helpers.dart';
import 'package:nouvella/features/auth/auth_models.dart';
import 'package:nouvella/features/circles/circle_models.dart';
import 'package:nouvella/features/circles/invite_code_helper.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Concrete [BackendAdapter] talking to a Supabase instance (public or self-hosted).
///
/// Creates an isolated [SupabaseClient] bound to [serverConfig] so users can
/// switch between default and self-hosted instances at runtime without restarting.
class SupabaseBackendAdapter implements BackendAdapter {
  SupabaseBackendAdapter({
    required ServerConfig serverConfig,
    this._sessionStorage,
    http.Client? httpClient,
  })  : _serverConfig = serverConfig,
        _httpClient = httpClient ?? http.Client(),
        _client = SupabaseClient(
          serverConfig.normalizedUrl,
          serverConfig.anonKey,
        ) {
    _authSubscription = _client.auth.onAuthStateChange.listen(
      (state) {
        final session = state.session;
        if (session != null) {
          unawaited(_persistSession(session));
        } else if (state.event == AuthChangeEvent.signedOut) {
          unawaited(_clearPersistedSession());
        }
      },
      onError: (_, _) {},
    );
  }

  static const String _encryptedBucket = 'encrypted-blobs';

  final ServerConfig _serverConfig;
  final SecureStorage? _sessionStorage;
  final http.Client _httpClient;
  final SupabaseClient _client;
  StreamSubscription<AuthState>? _authSubscription;
  final Set<RealtimeChannel> _activeChannels = <RealtimeChannel>{};
  final Set<StreamController<String>> _activeStreamControllers =
      <StreamController<String>>{};

  String get _sessionStorageKey {
    final encodedUrl = base64UrlEncode(utf8.encode(_serverConfig.normalizedUrl));
    return 'supabase_session_v1_$encodedUrl';
  }

  Future<void> _persistSession(Session session) async {
    final storage = _sessionStorage;
    if (storage == null) return;
    try {
      await storage.write(_sessionStorageKey, jsonEncode(session.toJson()));
    } catch (_) {}
  }

  Future<void> _clearPersistedSession() async {
    final storage = _sessionStorage;
    if (storage == null) return;
    try {
      await storage.delete(_sessionStorageKey);
    } catch (_) {}
  }

  @override
  ServerConfig get serverConfig => _serverConfig;

  @override
  Future<BackendHealthResult> testConnection(ServerConfig config) async {
    final validationError = ServerConfig.validate(
      serverUrl: config.serverUrl,
      anonKey: config.anonKey,
    );
    if (validationError != null) {
      return BackendHealthResult(reachable: false, message: validationError);
    }

    final sw = Stopwatch()..start();
    try {
      // Use `/auth/v1/settings`: CORS-enabled for web clients, works with both
      // legacy JWT `anon` keys and `sb_publishable_*` keys, and reports whether
      // anonymous sign-ins are enabled.
      final uri = Uri.parse('${config.normalizedUrl}/auth/v1/settings');
      final response = await _httpClient
          .get(
            uri,
            headers: <String, String>{
              'apikey': config.anonKey,
              'Accept': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 8));
      sw.stop();

      if (response.statusCode >= 200 && response.statusCode < 300) {
        try {
          final body = jsonDecode(response.body);
          if (body is Map<String, dynamic>) {
            final external = body['external'];
            if (external is Map<String, dynamic> &&
                external['anonymous_users'] == false) {
              return BackendHealthResult(
                reachable: true,
                message:
                    'Server erreichbar (HTTP ${response.statusCode}), aber "Allow anonymous sign-ins" ist in Supabase Auth deaktiviert.',
                latencyMs: sw.elapsedMilliseconds,
              );
            }
          }
        } catch (_) {
          // Non-JSON or unexpected structure; treat 2xx as reachable.
        }
        return BackendHealthResult(
          reachable: true,
          message: 'Verbindung erfolgreich (HTTP ${response.statusCode}).',
          latencyMs: sw.elapsedMilliseconds,
        );
      }

      final detail = response.body.trim();
      final snippet = detail.length > 160 ? '${detail.substring(0, 160)}…' : detail;
      return BackendHealthResult(
        reachable: false,
        message: snippet.isEmpty
            ? 'Instanz antwortete mit HTTP ${response.statusCode}.'
            : 'HTTP ${response.statusCode}: $snippet',
        latencyMs: sw.elapsedMilliseconds,
      );
    } catch (e) {
      sw.stop();
      return BackendHealthResult(
        reachable: false,
        message: 'Instanz nicht erreichbar: $e',
        latencyMs: sw.elapsedMilliseconds,
      );
    }
  }

  @override
  Future<AuthSession> signInAnonymously({String? pseudonym}) async {
    final existing = _client.auth.currentUser;
    if (existing != null) {
      return AuthSession(
        userId: existing.id,
        isAnonymous: existing.isAnonymous,
        pseudonym: pseudonym,
      );
    }

    // Attempt to restore a persisted session for this server URL so the device
    // keeps its Supabase user_id, circles, and registered device across restarts.
    final persisted = await _sessionStorage?.read(_sessionStorageKey);
    if (persisted != null && persisted.isNotEmpty) {
      try {
        final recovered = await _client.auth.recoverSession(persisted);
        final recoveredUser = recovered.user ?? _client.auth.currentUser;
        if (recoveredUser != null) {
          if (recovered.session != null) {
            await _persistSession(recovered.session!);
          }
          return AuthSession(
            userId: recoveredUser.id,
            isAnonymous: recoveredUser.isAnonymous,
            pseudonym: pseudonym,
          );
        }
      } catch (_) {
        await _clearPersistedSession();
      }
    }

    final response = await _client.auth.signInAnonymously();
    final user = response.user;
    if (user == null) {
      throw StateError('Anonyme Supabase-Anmeldung lieferte keinen Benutzer.');
    }
    if (response.session != null) {
      await _persistSession(response.session!);
    }

    return AuthSession(
      userId: user.id,
      isAnonymous: true,
      pseudonym: pseudonym,
    );
  }

  @override
  Future<void> registerDevice(DeviceRegistration registration) async {
    await _client.from('devices').upsert(registration.toInsertMap());
  }

  @override
  Future<void> publishKeyBundle(PublicKeyBundle bundle) async {
    await _client.from('key_bundles').upsert(bundle.toMap());
  }

  @override
  Future<List<PublicKeyBundle>> fetchCircleKeyBundles(String circleId) async {
    final memberRows = await _client
        .from('circle_members')
        .select('user_id')
        .eq('circle_id', circleId);

    final userIds = (memberRows as List<dynamic>)
        .map((row) => (row as Map<String, dynamic>)['user_id'] as String)
        .toList(growable: false);

    if (userIds.isEmpty) return const <PublicKeyBundle>[];

    final bundleRows = await _client
        .from('key_bundles')
        .select()
        .inFilter('user_id', userIds);

    return (bundleRows as List<dynamic>)
        .map((row) => PublicKeyBundle.fromMap(row as Map<String, dynamic>))
        .toList(growable: false);
  }

  @override
  Future<Circle> createCircle({required String localName}) async {
    final user = _client.auth.currentUser;
    if (user == null) {
      throw StateError('Nicht angemeldet: Zuerst signInAnonymously ausführen.');
    }

    final inserted = await _client
        .from('circles')
        .insert(<String, dynamic>{'created_by': user.id})
        .select()
        .single();

    final circleId = inserted['id'] as String;
    final createdAt = DateTime.parse(inserted['created_at'] as String).toUtc();

    return Circle(
      id: circleId,
      createdBy: user.id,
      createdAt: createdAt,
      localName: localName,
      members: <CircleMember>[
        CircleMember(
          circleId: circleId,
          userId: user.id,
          role: CircleRole.owner,
          joinedAt: createdAt,
          localNickname: 'Ich',
        ),
      ],
    );
  }

  @override
  Future<List<Circle>> listCircles() async {
    final rows = await _client
        .from('circles')
        .select('id, created_by, created_at, circle_members(circle_id, user_id, role, joined_at)')
        .order('created_at', ascending: false);

    return (rows as List<dynamic>).map((raw) {
      final map = raw as Map<String, dynamic>;
      final id = map['id'] as String;
      final memberList = (map['circle_members'] as List<dynamic>? ?? const <dynamic>[])
          .map((m) {
            final mm = m as Map<String, dynamic>;
            return CircleMember(
              circleId: mm['circle_id'] as String,
              userId: mm['user_id'] as String,
              role: CircleRole.fromWire(mm['role'] as String),
              joinedAt: DateTime.parse(mm['joined_at'] as String).toUtc(),
            );
          })
          .toList(growable: false);

      return Circle(
        id: id,
        createdBy: map['created_by'] as String,
        createdAt: DateTime.parse(map['created_at'] as String).toUtc(),
        localName: 'Kreis ${shortId(id, maxLength: 6, ellipsis: false)}',
        members: memberList,
      );
    }).toList(growable: false);
  }

  @override
  Future<void> leaveCircle(String circleId) async {
    final user = _client.auth.currentUser;
    if (user == null) {
      throw StateError('Nicht angemeldet.');
    }
    await _client
        .from('circle_members')
        .delete()
        .eq('circle_id', circleId)
        .eq('user_id', user.id);
  }

  @override
  Future<void> deleteCircle(String circleId) async {
    await _client.from('circles').delete().eq('id', circleId);
  }

  @override
  Future<CircleInvite> createCircleInvite({
    required String circleId,
    int ttlHours = 24,
    int maxUses = 5,
  }) async {
    final code = InviteCodeHelper.generateCode();
    final codeHash = await InviteCodeHelper.hashCodeForServer(code);

    final result = await _client.rpc(
      'create_circle_invite',
      params: <String, dynamic>{
        'p_circle_id': circleId,
        'p_code_hash': codeHash,
        'p_ttl_hours': ttlHours,
        'p_max_uses': maxUses,
      },
    );

    final row = result is List
        ? (result.first as Map<String, dynamic>)
        : (result as Map<String, dynamic>);

    return CircleInvite(
      inviteId: row['invite_id'] as String,
      circleId: row['circle_id'] as String,
      code: code,
      expiresAt: DateTime.parse(row['expires_at'] as String).toUtc(),
      maxUses: (row['max_uses'] as num).toInt(),
    );
  }

  @override
  Future<String> joinCircleByInvite(String code) async {
    final codeHash = await InviteCodeHelper.hashCodeForServer(code);
    final circleId = await _client.rpc(
      'join_circle_by_invite',
      params: <String, dynamic>{
        'p_code_hash': codeHash,
      },
    );
    return circleId as String;
  }

  @override
  Future<void> sendEncryptedEnvelope(EncryptedEnvelope envelope) async {
    await _client.from('encrypted_messages').insert(envelope.toMap());
  }

  @override
  Future<List<EncryptedEnvelope>> fetchEncryptedEnvelopes({
    required String circleId,
    DateTime? since,
    int limit = 20,
  }) async {
    var query = _client
        .from('encrypted_messages')
        .select()
        .eq('circle_id', circleId)
        .gt('expires_at', DateTime.now().toUtc().toIso8601String());

    if (since != null) {
      query = query.gt('created_at', since.toUtc().toIso8601String());
    }

    final rows = await query.order('created_at', ascending: false).limit(limit);
    return (rows as List<dynamic>)
        .map((row) => EncryptedEnvelope.fromMap(row as Map<String, dynamic>))
        .toList(growable: false);
  }

  @override
  Stream<String> subscribeToCircleMessages(String circleId) {
    final controller = StreamController<String>.broadcast();
    final channel = _client.channel('circle-messages-$circleId');

    _activeChannels.add(channel);
    _activeStreamControllers.add(controller);

    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'encrypted_messages',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'circle_id',
            value: circleId,
          ),
          callback: (payload) {
            final msgId = payload.newRecord['id'] as String? ?? '';
            if (!controller.isClosed) {
              controller.add(msgId);
            }
          },
        )
        .subscribe();

    controller.onCancel = () {
      _activeChannels.remove(channel);
      _activeStreamControllers.remove(controller);
      unawaited(_client.removeChannel(channel));
      if (!controller.isClosed) {
        unawaited(controller.close());
      }
    };

    return controller.stream;
  }

  @override
  Future<String> uploadEncryptedBlob({
    required String circleId,
    required String messageId,
    required Uint8List encryptedBytes,
  }) async {
    final path = '$circleId/$messageId.bin';
    await _client.storage.from(_encryptedBucket).uploadBinary(
          path,
          encryptedBytes,
          fileOptions: const FileOptions(
            contentType: 'application/octet-stream',
            upsert: false,
          ),
        );
    return path;
  }

  @override
  Future<Uint8List> downloadEncryptedBlob(String storagePath) async {
    return _client.storage.from(_encryptedBucket).download(storagePath);
  }

  @override
  Future<void> triggerPushNotify({
    required String circleId,
    required String messageId,
    required String senderDeviceId,
  }) async {
    await _client.functions.invoke(
      'push-notify',
      body: <String, dynamic>{
        'circle_id': circleId,
        'message_id': messageId,
        'sender_device_id': senderDeviceId,
      },
    );
  }

  @override
  Future<void> dispose() async {
    await _authSubscription?.cancel();
    final channels = List<RealtimeChannel>.of(_activeChannels);
    _activeChannels.clear();
    for (final channel in channels) {
      await _client.removeChannel(channel);
    }
    final controllers = List<StreamController<String>>.of(_activeStreamControllers);
    _activeStreamControllers.clear();
    for (final controller in controllers) {
      if (!controller.isClosed) {
        await controller.close();
      }
    }
    await _client.dispose();
    _httpClient.close();
  }
}
