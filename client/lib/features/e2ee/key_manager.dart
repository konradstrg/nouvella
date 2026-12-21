import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';

/// Public cryptographic key bundle safe to publish to the relay backend.
/// Contains ONLY public keys — NEVER private key material.
class PublicKeyBundle {
  const PublicKeyBundle({
    required this.userId,
    required this.deviceId,
    required this.identityPublicKeyBase64,
    required this.signedPreKeyBase64,
    this.signedPreKeySignatureBase64,
    required this.keyVersion,
    required this.updatedAt,
  });

  final String userId;
  final String deviceId;
  final String identityPublicKeyBase64;
  final String signedPreKeyBase64;
  final String? signedPreKeySignatureBase64;
  final int keyVersion;
  final DateTime updatedAt;

  /// Human-readable short fingerprint for out-of-band safety number verification.
  String get shortFingerprint {
    final cleaned = identityPublicKeyBase64.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    final prefix = cleaned.length >= 16 ? cleaned.substring(0, 16) : cleaned;
    final groups = <String>[];
    for (var i = 0; i < prefix.length; i += 4) {
      final end = (i + 4 <= prefix.length) ? i + 4 : prefix.length;
      groups.add(prefix.substring(i, end).toUpperCase());
    }
    return groups.join('-');
  }

  Map<String, dynamic> toMap() => {
        'user_id': userId,
        'device_id': deviceId,
        'identity_pub_key': identityPublicKeyBase64,
        'signed_prekey': signedPreKeyBase64,
        'signed_prekey_sig': signedPreKeySignatureBase64,
        'key_version': keyVersion,
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  factory PublicKeyBundle.fromMap(Map<String, dynamic> map) {
    return PublicKeyBundle(
      userId: map['user_id'] as String,
      deviceId: map['device_id'] as String,
      identityPublicKeyBase64: map['identity_pub_key'] as String,
      signedPreKeyBase64: map['signed_prekey'] as String,
      signedPreKeySignatureBase64: map['signed_prekey_sig'] as String?,
      keyVersion: (map['key_version'] as num?)?.toInt() ?? 1,
      updatedAt: DateTime.parse(map['updated_at'] as String).toUtc(),
    );
  }
}

/// Local device keypair material held strictly in device memory / secure storage.
class LocalDeviceKeyPair {
  const LocalDeviceKeyPair({
    required this.publicKeyBytes,
    required this.privateKeyBytes,
    required this.keyVersion,
  });

  final Uint8List publicKeyBytes;
  final Uint8List privateKeyBytes;
  final int keyVersion;

  String get publicKeyBase64 => base64Encode(publicKeyBytes);
}

/// Contract for generating, persisting, loading, and rotating local E2EE keys.
///
/// AUDIT NOTICE:
/// Before production release, replace/augment this scaffold with an audited
/// key-management design covering:
/// - Ed25519 identity keys signing X25519 prekeys (X3DH / PQ-hybrid)
/// - Hardware-backed key protection where available
/// - Explicit key rotation & multi-device revocation
abstract class KeyManager {
  /// Returns existing local device keypair or generates and stores a new one.
  Future<LocalDeviceKeyPair> getOrCreateDeviceKeyPair();

  /// Loads the local device keypair or throws [KeyNotFoundException].
  Future<LocalDeviceKeyPair> loadDeviceKeyPair();

  /// Rotates the local device keypair and increments `keyVersion`.
  Future<LocalDeviceKeyPair> rotateDeviceKeyPair();

  /// Builds a publishable [PublicKeyBundle] (public keys only).
  Future<PublicKeyBundle> exportPublicKeyBundle({
    required String userId,
    required String deviceId,
  });

  /// Deletes local private keys from secure storage.
  Future<void> clearKeys();
}

/// Reference [KeyManager] implementation using `package:cryptography` (X25519)
/// and [SecureStorage].
///
/// AUDIT / NATIVE CRYPTO NOTE:
/// `package:cryptography` provides pure-Dart (and optional native via
/// `cryptography_flutter`) primitives. For production E2EE, evaluate migrating
/// sensitive key operations to audited native bindings (`flutter_rust_bridge`
/// + `libsodium` / `ring` / OpenMLS) so private key buffers can be zeroized.
class SecureKeyManager implements KeyManager {
  SecureKeyManager({
    required this._storage,
    X25519? x25519,
  }) : _x25519 = x25519 ?? X25519();

  static const String _privateKeyStorageKey = 'e2ee_x25519_private_key_b64';
  static const String _publicKeyStorageKey = 'e2ee_x25519_public_key_b64';
  static const String _keyVersionStorageKey = 'e2ee_key_version';

  final SecureStorage _storage;
  final X25519 _x25519;

  @override
  Future<LocalDeviceKeyPair> getOrCreateDeviceKeyPair() async {
    try {
      return await loadDeviceKeyPair();
    } on KeyNotFoundException {
      return _generateAndPersist(version: 1);
    }
  }

  @override
  Future<LocalDeviceKeyPair> loadDeviceKeyPair() async {
    final privB64 = await _storage.read(_privateKeyStorageKey);
    final pubB64 = await _storage.read(_publicKeyStorageKey);
    final versionRaw = await _storage.read(_keyVersionStorageKey);

    if (privB64 == null || pubB64 == null) {
      throw const KeyNotFoundException(
        'Kein lokales E2EE-Schlüsselpaar im SecureStorage gefunden.',
      );
    }

    try {
      final privateBytes = Uint8List.fromList(base64Decode(privB64));
      final publicBytes = Uint8List.fromList(base64Decode(pubB64));
      final version = int.tryParse(versionRaw ?? '1') ?? 1;
      if (privateBytes.length != 32 || publicBytes.length != 32) {
        throw const CryptoException('Ungültige X25519-Schlüssellänge im Speicher.');
      }
      return LocalDeviceKeyPair(
        publicKeyBytes: publicBytes,
        privateKeyBytes: privateBytes,
        keyVersion: version,
      );
    } on CryptoException {
      rethrow;
    } catch (e) {
      throw CryptoException('Lokales Schlüsselpaar konnte nicht geladen werden.', e);
    }
  }

  @override
  Future<LocalDeviceKeyPair> rotateDeviceKeyPair() async {
    var nextVersion = 1;
    try {
      final current = await loadDeviceKeyPair();
      nextVersion = current.keyVersion + 1;
    } on KeyNotFoundException {
      nextVersion = 1;
    }
    return _generateAndPersist(version: nextVersion);
  }

  @override
  Future<PublicKeyBundle> exportPublicKeyBundle({
    required String userId,
    required String deviceId,
  }) async {
    final pair = await getOrCreateDeviceKeyPair();
    final pubB64 = pair.publicKeyBase64;
    // NOTE(audit): In this v1 scaffold, identity_pub_key and signed_prekey both
    // reference the device X25519 key without an Ed25519 signature yet.
    // Production MUST separate Ed25519 identity keys from signed X25519 prekeys.
    return PublicKeyBundle(
      userId: userId,
      deviceId: deviceId,
      identityPublicKeyBase64: pubB64,
      signedPreKeyBase64: pubB64,
      signedPreKeySignatureBase64: null,
      keyVersion: pair.keyVersion,
      updatedAt: DateTime.now().toUtc(),
    );
  }

  @override
  Future<void> clearKeys() async {
    await _storage.delete(_privateKeyStorageKey);
    await _storage.delete(_publicKeyStorageKey);
    await _storage.delete(_keyVersionStorageKey);
  }

  Future<LocalDeviceKeyPair> _generateAndPersist({required int version}) async {
    final keyPair = await _x25519.newKeyPair();
    final privateBytes = Uint8List.fromList(await keyPair.extractPrivateKeyBytes());
    final publicKey = await keyPair.extractPublicKey();
    final publicBytes = Uint8List.fromList(publicKey.bytes);

    await _storage.write(_privateKeyStorageKey, base64Encode(privateBytes));
    await _storage.write(_publicKeyStorageKey, base64Encode(publicBytes));
    await _storage.write(_keyVersionStorageKey, version.toString());

    return LocalDeviceKeyPair(
      publicKeyBytes: publicBytes,
      privateKeyBytes: privateBytes,
      keyVersion: version,
    );
  }
}
