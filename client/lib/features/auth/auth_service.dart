import 'package:flutter/foundation.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/auth/auth_models.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:uuid/uuid.dart';

/// Coordinates anonymous/pseudonymous sign-in, stable local device ID creation,
/// and device registration on the active backend.
class AuthService {
  AuthService({
    required this._backend,
    required this._secureStorage,
    Uuid? uuid,
  }) : _uuid = uuid ?? const Uuid();

  static const String _deviceIdStorageKey = 'widgetsketch_device_id';

  final BackendAdapter _backend;
  final SecureStorage _secureStorage;
  final Uuid _uuid;

  AuthSession? _session;
  DeviceRegistration? _device;

  AuthSession? get session => _session;
  DeviceRegistration? get device => _device;

  Future<String> _getOrCreateDeviceId(String userId) async {
    final key = '${_deviceIdStorageKey}_$userId';
    final existing = await _secureStorage.read(key);
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    final generated = _uuid.v4();
    await _secureStorage.write(key, generated);
    return generated;
  }

  /// Signs in anonymously (no email/phone required) and registers this device.
  Future<({AuthSession session, DeviceRegistration device})> initializeDevice({
    String? pseudonym,
    String? pushToken,
  }) async {
    final session = await _backend.signInAnonymously(pseudonym: pseudonym);
    final deviceId = await _getOrCreateDeviceId(session.userId);

    final isIos = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
    final platform = isIos ? DevicePlatform.ios : DevicePlatform.android;
    final provider = isIos ? PushProvider.apns : PushProvider.fcm;
    final now = DateTime.now().toUtc();

    final registration = DeviceRegistration(
      id: deviceId,
      userId: session.userId,
      platform: platform,
      pushProvider: pushToken != null ? provider : null,
      pushToken: pushToken,
      deviceLabel: pseudonym ?? (isIos ? 'iPhone' : 'Android'),
      createdAt: now,
      lastSeenAt: now,
    );

    await _backend.registerDevice(registration);

    _session = session;
    _device = registration;

    return (session: session, device: registration);
  }
}
