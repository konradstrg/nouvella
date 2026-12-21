import 'package:flutter/foundation.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/auth/auth_models.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:uuid/uuid.dart';

/// Coordinates anonymous/pseudonymous sign-in, stable local device ID creation,
/// device registration, and uploading ONLY the public [PublicKeyBundle].
class AuthService {
  AuthService({
    required this._backend,
    required this._keyManager,
    required this._secureStorage,
    Uuid? uuid,
  }) : _uuid = uuid ?? const Uuid();

  static const String _deviceIdStorageKey = 'widgetsketch_device_id';

  final BackendAdapter _backend;
  final KeyManager _keyManager;
  final SecureStorage _secureStorage;
  final Uuid _uuid;

  AuthSession? _session;
  DeviceRegistration? _device;
  PublicKeyBundle? _publicKeyBundle;

  AuthSession? get session => _session;
  DeviceRegistration? get device => _device;
  PublicKeyBundle? get publicKeyBundle => _publicKeyBundle;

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

  /// Signs in anonymously (no email/phone required), registers this device, and
  /// publishes its public key bundle to the active backend.
  Future<({AuthSession session, DeviceRegistration device, PublicKeyBundle bundle})>
      initializeDevice({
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

    final bundle = await _keyManager.exportPublicKeyBundle(
      userId: session.userId,
      deviceId: deviceId,
    );
    await _backend.publishKeyBundle(bundle);

    _session = session;
    _device = registration;
    _publicKeyBundle = bundle;

    return (session: session, device: registration, bundle: bundle);
  }

  /// Rotates the device's X25519 prekey (keeping the Ed25519 identity key
  /// stable) and republishes the newly signed [PublicKeyBundle].
  Future<PublicKeyBundle> rotatePreKeyAndRepublish() async {
    final currentSession = _session;
    final currentDevice = _device;
    if (currentSession == null || currentDevice == null) {
      throw StateError('Gerät ist noch nicht initialisiert.');
    }

    await _keyManager.rotateDeviceKeyPair();
    final updatedBundle = await _keyManager.exportPublicKeyBundle(
      userId: currentSession.userId,
      deviceId: currentDevice.id,
    );
    await _backend.publishKeyBundle(updatedBundle);
    _publicKeyBundle = updatedBundle;
    return updatedBundle;
  }
}
