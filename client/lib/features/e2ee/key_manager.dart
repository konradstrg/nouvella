import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';

/// Public cryptographic key bundle safe to publish to the relay backend.
/// Contains ONLY public keys and the Ed25519 signature over the X25519 prekey —
/// NEVER private key material.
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

  /// Base64-encoded Ed25519 identity public key (32 bytes).
  final String identityPublicKeyBase64;

  /// Base64-encoded X25519 prekey (32 bytes) used for ECDH key agreement.
  final String signedPreKeyBase64;

  /// Base64-encoded Ed25519 signature (64 bytes) over
  /// `widgetsketch.prekey.v2|<deviceId>|<signedPreKeyBase64>`.
  final String? signedPreKeySignatureBase64;

  final int keyVersion;
  final DateTime updatedAt;

  /// Human-readable short fingerprint of the Ed25519 identity key for
  /// out-of-band safety number verification.
  String get shortFingerprint => formatShortFingerprint(identityPublicKeyBase64);

  static String formatShortFingerprint(String publicKeyBase64) {
    final cleaned = publicKeyBase64.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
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

/// Local device key material held strictly in device memory / secure storage.
///
/// Separates:
/// - Long-term **Ed25519 identity keypair** (authenticates prekeys & envelopes)
/// - Rotatable **X25519 prekey pair** (ECDH key agreement for message decryption)
class LocalDeviceKeyPair {
  const LocalDeviceKeyPair({
    required this.identityPublicKeyBytes,
    required this.identityPrivateKeyBytes,
    required this.preKeyPublicBytes,
    required this.preKeyPrivateBytes,
    required this.keyVersion,
  });

  final Uint8List identityPublicKeyBytes;
  final Uint8List identityPrivateKeyBytes;
  final Uint8List preKeyPublicBytes;
  final Uint8List preKeyPrivateBytes;
  final int keyVersion;

  String get identityPublicKeyBase64 => base64Encode(identityPublicKeyBytes);
  String get preKeyPublicBase64 => base64Encode(preKeyPublicBytes);

  /// Compatibility getter pointing to the X25519 prekey public bytes.
  Uint8List get publicKeyBytes => preKeyPublicBytes;
  Uint8List get privateKeyBytes => preKeyPrivateBytes;
  String get publicKeyBase64 => preKeyPublicBase64;
}

/// Contract for generating, persisting, loading, rotating, and verifying
/// device E2EE keys.
abstract class KeyManager {
  /// Returns existing local device key material or generates and stores new keys.
  Future<LocalDeviceKeyPair> getOrCreateDeviceKeyPair();

  /// Loads the local device key material or throws [KeyNotFoundException].
  Future<LocalDeviceKeyPair> loadDeviceKeyPair();

  /// Rotates the X25519 prekey while preserving the long-term Ed25519 identity
  /// key, and increments `keyVersion`.
  Future<LocalDeviceKeyPair> rotateDeviceKeyPair();

  /// Builds a publishable [PublicKeyBundle] with a valid Ed25519 signature over
  /// the device's X25519 prekey.
  Future<PublicKeyBundle> exportPublicKeyBundle({
    required String userId,
    required String deviceId,
  });

  /// Verifies the Ed25519 signature of [bundle.signedPreKeyBase64].
  /// Returns `false` if signature is missing or invalid.
  Future<bool> verifyPublicKeyBundle(PublicKeyBundle bundle);

  /// Deletes all local private keys from secure storage.
  Future<void> clearKeys();
}

/// Reference [KeyManager] implementation using `package:cryptography`
/// (Ed25519 identity key + signed X25519 prekey) backed by [SecureStorage].
///
/// AUDIT / NATIVE CRYPTO NOTE:
/// Pure-Dart buffers cannot guarantee constant-time memory zeroization;
/// evaluate `flutter_rust_bridge` + `libsodium` / `openmls` during a formal audit.
class SecureKeyManager implements KeyManager {
  SecureKeyManager({
    required this._storage,
    X25519? x25519,
    Ed25519? ed25519,
  })  : _x25519 = x25519 ?? X25519(),
        _ed25519 = ed25519 ?? Ed25519();

  static const String _identityPrivateStorageKey = 'e2ee_ed25519_identity_priv_b64';
  static const String _identityPublicStorageKey = 'e2ee_ed25519_identity_pub_b64';
  static const String _preKeyPrivateStorageKey = 'e2ee_x25519_private_key_b64';
  static const String _preKeyPublicStorageKey = 'e2ee_x25519_public_key_b64';
  static const String _keyVersionStorageKey = 'e2ee_key_version';

  final SecureStorage _storage;
  final X25519 _x25519;
  final Ed25519 _ed25519;

  static List<int> _preKeySignaturePayload({
    required String deviceId,
    required String signedPreKeyBase64,
  }) {
    return utf8.encode('widgetsketch.prekey.v2|$deviceId|$signedPreKeyBase64');
  }

  @override
  Future<LocalDeviceKeyPair> getOrCreateDeviceKeyPair() async {
    try {
      return await loadDeviceKeyPair();
    } on KeyNotFoundException {
      return _generateAndPersistAll(version: 1);
    }
  }

  @override
  Future<LocalDeviceKeyPair> loadDeviceKeyPair() async {
    final prePrivB64 = await _storage.read(_preKeyPrivateStorageKey);
    final prePubB64 = await _storage.read(_preKeyPublicStorageKey);
    final versionRaw = await _storage.read(_keyVersionStorageKey);

    if (prePrivB64 == null || prePubB64 == null) {
      throw const KeyNotFoundException(
        'Kein lokales E2EE-Schlüsselpaar im SecureStorage gefunden.',
      );
    }

    // Smooth upgrade path for v1 installs that only had an X25519 key stored:
    // generate and persist the separate Ed25519 identity key once.
    var idPrivB64 = await _storage.read(_identityPrivateStorageKey);
    var idPubB64 = await _storage.read(_identityPublicStorageKey);
    if (idPrivB64 == null || idPubB64 == null) {
      final identityPair = await _ed25519.newKeyPair();
      final idPriv = Uint8List.fromList(await identityPair.extractPrivateKeyBytes());
      final idPub = Uint8List.fromList((await identityPair.extractPublicKey()).bytes);
      idPrivB64 = base64Encode(idPriv);
      idPubB64 = base64Encode(idPub);
      await _storage.write(_identityPrivateStorageKey, idPrivB64);
      await _storage.write(_identityPublicStorageKey, idPubB64);
    }

    try {
      final idPrivBytes = Uint8List.fromList(base64Decode(idPrivB64));
      final idPubBytes = Uint8List.fromList(base64Decode(idPubB64));
      final prePrivBytes = Uint8List.fromList(base64Decode(prePrivB64));
      final prePubBytes = Uint8List.fromList(base64Decode(prePubB64));
      final version = int.tryParse(versionRaw ?? '1') ?? 1;

      if (idPrivBytes.length != 32 ||
          idPubBytes.length != 32 ||
          prePrivBytes.length != 32 ||
          prePubBytes.length != 32) {
        throw const CryptoException('Ungültige Schlüssellänge im SecureStorage.');
      }

      return LocalDeviceKeyPair(
        identityPublicKeyBytes: idPubBytes,
        identityPrivateKeyBytes: idPrivBytes,
        preKeyPublicBytes: prePubBytes,
        preKeyPrivateBytes: prePrivBytes,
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
    LocalDeviceKeyPair current;
    try {
      current = await loadDeviceKeyPair();
    } on KeyNotFoundException {
      return _generateAndPersistAll(version: 1);
    }

    // Rotate X25519 prekey while keeping the Ed25519 identity key stable
    final newPrePair = await _x25519.newKeyPair();
    final newPrePriv = Uint8List.fromList(await newPrePair.extractPrivateKeyBytes());
    final newPrePub = Uint8List.fromList((await newPrePair.extractPublicKey()).bytes);
    final nextVersion = current.keyVersion + 1;

    await _storage.write(_preKeyPrivateStorageKey, base64Encode(newPrePriv));
    await _storage.write(_preKeyPublicStorageKey, base64Encode(newPrePub));
    await _storage.write(_keyVersionStorageKey, nextVersion.toString());

    return LocalDeviceKeyPair(
      identityPublicKeyBytes: current.identityPublicKeyBytes,
      identityPrivateKeyBytes: current.identityPrivateKeyBytes,
      preKeyPublicBytes: newPrePub,
      preKeyPrivateBytes: newPrePriv,
      keyVersion: nextVersion,
    );
  }

  @override
  Future<PublicKeyBundle> exportPublicKeyBundle({
    required String userId,
    required String deviceId,
  }) async {
    final pair = await getOrCreateDeviceKeyPair();
    final preKeyB64 = pair.preKeyPublicBase64;
    final identityKeyPairData = SimpleKeyPairData(
      pair.identityPrivateKeyBytes,
      publicKey: SimplePublicKey(
        pair.identityPublicKeyBytes,
        type: KeyPairType.ed25519,
      ),
      type: KeyPairType.ed25519,
    );

    final signature = await _ed25519.sign(
      _preKeySignaturePayload(
        deviceId: deviceId,
        signedPreKeyBase64: preKeyB64,
      ),
      keyPair: identityKeyPairData,
    );

    return PublicKeyBundle(
      userId: userId,
      deviceId: deviceId,
      identityPublicKeyBase64: pair.identityPublicKeyBase64,
      signedPreKeyBase64: preKeyB64,
      signedPreKeySignatureBase64: base64Encode(signature.bytes),
      keyVersion: pair.keyVersion,
      updatedAt: DateTime.now().toUtc(),
    );
  }

  @override
  Future<bool> verifyPublicKeyBundle(PublicKeyBundle bundle) async {
    final sigB64 = bundle.signedPreKeySignatureBase64;
    if (sigB64 == null || sigB64.isEmpty) {
      return false;
    }

    try {
      final idPubBytes = base64Decode(bundle.identityPublicKeyBase64);
      final sigBytes = base64Decode(sigB64);
      final preKeyBytes = base64Decode(bundle.signedPreKeyBase64);
      if (idPubBytes.length != 32 ||
          preKeyBytes.length != 32 ||
          sigBytes.length != 64) {
        return false;
      }

      final signature = Signature(
        sigBytes,
        publicKey: SimplePublicKey(idPubBytes, type: KeyPairType.ed25519),
      );

      return await _ed25519.verify(
        _preKeySignaturePayload(
          deviceId: bundle.deviceId,
          signedPreKeyBase64: bundle.signedPreKeyBase64,
        ),
        signature: signature,
      );
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> clearKeys() async {
    await _storage.delete(_identityPrivateStorageKey);
    await _storage.delete(_identityPublicStorageKey);
    await _storage.delete(_preKeyPrivateStorageKey);
    await _storage.delete(_preKeyPublicStorageKey);
    await _storage.delete(_keyVersionStorageKey);
  }

  Future<LocalDeviceKeyPair> _generateAndPersistAll({required int version}) async {
    final identityPair = await _ed25519.newKeyPair();
    final idPriv = Uint8List.fromList(await identityPair.extractPrivateKeyBytes());
    final idPub = Uint8List.fromList((await identityPair.extractPublicKey()).bytes);

    final prePair = await _x25519.newKeyPair();
    final prePriv = Uint8List.fromList(await prePair.extractPrivateKeyBytes());
    final prePub = Uint8List.fromList((await prePair.extractPublicKey()).bytes);

    await _storage.write(_identityPrivateStorageKey, base64Encode(idPriv));
    await _storage.write(_identityPublicStorageKey, base64Encode(idPub));
    await _storage.write(_preKeyPrivateStorageKey, base64Encode(prePriv));
    await _storage.write(_preKeyPublicStorageKey, base64Encode(prePub));
    await _storage.write(_keyVersionStorageKey, version.toString());

    return LocalDeviceKeyPair(
      identityPublicKeyBytes: idPub,
      identityPrivateKeyBytes: idPriv,
      preKeyPublicBytes: prePub,
      preKeyPrivateBytes: prePriv,
      keyVersion: version,
    );
  }
}
