import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:uuid/uuid.dart';

/// Cryptographic contract for encrypting and decrypting widget payloads.
///
/// SECURITY / AUDIT NOTICE:
/// Do NOT treat any prototype implementation of this interface as audited
/// production cryptography. Before shipping to end users with E2EE security
/// claims, commission an independent cryptography review and evaluate native
/// audited bindings (`flutter_rust_bridge` + `libsodium` / MLS / Double Ratchet).
abstract class CipherService {
  /// Encrypts [payload] for [recipientPublicKeyBase64] and wraps it in an
  /// [EncryptedEnvelope] bound via AAD to [circleId], [senderDeviceId], and
  /// [recipientDeviceId].
  Future<EncryptedEnvelope> encryptEnvelope({
    required DecryptedPayload payload,
    required String circleId,
    required String senderDeviceId,
    required String recipientDeviceId,
    required String recipientPublicKeyBase64,
    Duration ttl = const Duration(days: 7),
  });

  /// Decrypts [envelope] using [recipientKeyPair] and verifies AEAD integrity
  /// and associated data (AAD).
  Future<DecryptedPayload> decryptEnvelope({
    required EncryptedEnvelope envelope,
    required LocalDeviceKeyPair recipientKeyPair,
  });
}

/// Prototype ECIES-style AEAD implementation:
/// - Key Agreement: Ephemeral X25519 x Recipient Static X25519
/// - KDF: HKDF-SHA256 (context-bound with domain separation label)
/// - AEAD: AES-256-GCM (12-byte random nonce, 128-bit auth tag)
/// - AAD: `v{version}|{circleId}|{senderDeviceId}|{recipientDeviceId}|{epkB64}`
///
/// LIMITATIONS (documented in `docs/e2ee-threat-model.md`):
/// - No sender authentication signature yet (planned: Ed25519 / X3DH / Double Ratchet).
/// - No post-compromise forward secrecy (ratcheting) yet.
/// - Pure-Dart `cryptography` buffers cannot guarantee constant-time memory zeroization;
///   plan migration to `flutter_rust_bridge` + `libsodium` or `cryptography_flutter`.
class X25519AesGcmCipherService implements CipherService {
  X25519AesGcmCipherService({
    X25519? x25519,
    AesGcm? aesGcm,
    Hkdf? hkdf,
    Uuid? uuid,
  })  : _x25519 = x25519 ?? X25519(),
        _aesGcm = aesGcm ?? AesGcm.with256bits(),
        _hkdf = hkdf ?? Hkdf(hmac: Hmac.sha256(), outputLength: 32),
        _uuid = uuid ?? const Uuid();

  static const String _hkdfInfoLabel = 'widgetsketch.e2ee.envelope.v1';

  final X25519 _x25519;
  final AesGcm _aesGcm;
  final Hkdf _hkdf;
  final Uuid _uuid;

  @override
  Future<EncryptedEnvelope> encryptEnvelope({
    required DecryptedPayload payload,
    required String circleId,
    required String senderDeviceId,
    required String recipientDeviceId,
    required String recipientPublicKeyBase64,
    Duration ttl = const Duration(days: 7),
  }) async {
    if (ttl <= Duration.zero || ttl > const Duration(days: 30)) {
      throw const CryptoException('TTL muss zwischen 1 Sekunde und 30 Tagen liegen.');
    }

    final Uint8List recipientPubBytes;
    try {
      recipientPubBytes = Uint8List.fromList(base64Decode(recipientPublicKeyBase64));
      if (recipientPubBytes.length != 32) {
        throw const CryptoException('Empfänger-Public-Key muss 32 Bytes (X25519) lang sein.');
      }
    } on CryptoException {
      rethrow;
    } catch (e) {
      throw CryptoException('Ungültiger Base64-Public-Key des Empfängers.', e);
    }

    // 1. Generate fresh ephemeral X25519 keypair per message
    final ephemeralKeyPair = await _x25519.newKeyPair();
    final ephemeralPublicKey = await ephemeralKeyPair.extractPublicKey();
    final ephemeralPubBase64 = base64Encode(ephemeralPublicKey.bytes);

    // 2. X25519 ECDH shared secret
    final remotePubKey = SimplePublicKey(
      recipientPubBytes,
      type: KeyPairType.x25519,
    );
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: ephemeralKeyPair,
      remotePublicKey: remotePubKey,
    );

    // 3. Derive 256-bit content encryption key via HKDF-SHA256
    final salt = <int>[...ephemeralPublicKey.bytes, ...recipientPubBytes];
    final contentKey = await _hkdf.deriveKey(
      secretKey: sharedSecret,
      nonce: salt,
      info: utf8.encode(_hkdfInfoLabel),
    );

    // 4. Encrypt plaintext with AES-256-GCM + AAD binding
    final nonce = _aesGcm.newNonce();
    final aad = _buildAad(
      version: EncryptedEnvelope.currentVersion,
      circleId: circleId,
      senderDeviceId: senderDeviceId,
      recipientDeviceId: recipientDeviceId,
      ephemeralPublicKeyBase64: ephemeralPubBase64,
    );

    final secretBox = await _aesGcm.encrypt(
      payload.toUtf8Bytes(),
      secretKey: contentKey,
      nonce: nonce,
      aad: aad,
    );

    final wireCipherObj = <String, dynamic>{
      'epk': ephemeralPubBase64,
      'ct': base64Encode(secretBox.cipherText),
      'mac': base64Encode(secretBox.mac.bytes),
    };

    final now = DateTime.now().toUtc();
    return EncryptedEnvelope(
      id: _uuid.v4(),
      circleId: circleId,
      senderDeviceId: senderDeviceId,
      recipientDeviceId: recipientDeviceId,
      envelopeVersion: EncryptedEnvelope.currentVersion,
      nonceBase64: base64Encode(secretBox.nonce),
      ciphertextBase64: base64Encode(utf8.encode(jsonEncode(wireCipherObj))),
      storagePath: null,
      expiresAt: now.add(ttl),
      createdAt: now,
    );
  }

  @override
  Future<DecryptedPayload> decryptEnvelope({
    required EncryptedEnvelope envelope,
    required LocalDeviceKeyPair recipientKeyPair,
  }) async {
    if (envelope.envelopeVersion != EncryptedEnvelope.currentVersion) {
      throw EnvelopeFormatException(
        'Nicht unterstützte Envelope-Version: ${envelope.envelopeVersion}',
      );
    }

    final Map<String, dynamic> wireCipherObj;
    final Uint8List nonceBytes;
    final Uint8List epkBytes;
    final Uint8List cipherBytes;
    final Uint8List macBytes;
    final String epkBase64;

    try {
      nonceBytes = Uint8List.fromList(base64Decode(envelope.nonceBase64));
      final decodedJson = utf8.decode(base64Decode(envelope.ciphertextBase64));
      final parsed = jsonDecode(decodedJson);
      if (parsed is! Map<String, dynamic>) {
        throw const EnvelopeFormatException('Ciphertext-Container ist kein JSON-Objekt.');
      }
      wireCipherObj = parsed;
      epkBase64 = wireCipherObj['epk'] as String;
      epkBytes = Uint8List.fromList(base64Decode(epkBase64));
      cipherBytes = Uint8List.fromList(base64Decode(wireCipherObj['ct'] as String));
      macBytes = Uint8List.fromList(base64Decode(wireCipherObj['mac'] as String));
    } on EnvelopeFormatException {
      rethrow;
    } catch (e) {
      throw EnvelopeFormatException('Ciphertext-Container konnte nicht dekodiert werden.', e);
    }

    if (epkBytes.length != 32 || nonceBytes.length != 12 || macBytes.length != 16) {
      throw const EnvelopeFormatException(
        'Ungültige Längen für ephemeral Public Key, Nonce oder Auth-Tag.',
      );
    }

    try {
      final recipientKeyPairData = SimpleKeyPairData(
        recipientKeyPair.privateKeyBytes,
        publicKey: SimplePublicKey(
          recipientKeyPair.publicKeyBytes,
          type: KeyPairType.x25519,
        ),
        type: KeyPairType.x25519,
      );

      final sharedSecret = await _x25519.sharedSecretKey(
        keyPair: recipientKeyPairData,
        remotePublicKey: SimplePublicKey(epkBytes, type: KeyPairType.x25519),
      );

      final salt = <int>[...epkBytes, ...recipientKeyPair.publicKeyBytes];
      final contentKey = await _hkdf.deriveKey(
        secretKey: sharedSecret,
        nonce: salt,
        info: utf8.encode(_hkdfInfoLabel),
      );

      final aad = _buildAad(
        version: envelope.envelopeVersion,
        circleId: envelope.circleId,
        senderDeviceId: envelope.senderDeviceId,
        recipientDeviceId: envelope.recipientDeviceId ?? '',
        ephemeralPublicKeyBase64: epkBase64,
      );

      final cleartextBytes = await _aesGcm.decrypt(
        SecretBox(cipherBytes, nonce: nonceBytes, mac: Mac(macBytes)),
        secretKey: contentKey,
        aad: aad,
      );

      return DecryptedPayload.fromUtf8Bytes(Uint8List.fromList(cleartextBytes));
    } on SecretBoxAuthenticationError catch (e) {
      throw DecryptionFailedException(
        'AEAD-Authentifizierung fehlgeschlagen (falscher Schlüssel oder manipulierte Daten).',
        e,
      );
    } on EnvelopeFormatException {
      rethrow;
    } catch (e) {
      throw DecryptionFailedException('Entschlüsselung fehlgeschlagen.', e);
    }
  }

  List<int> _buildAad({
    required int version,
    required String circleId,
    required String senderDeviceId,
    required String recipientDeviceId,
    required String ephemeralPublicKeyBase64,
  }) {
    return utf8.encode(
      'v$version|$circleId|$senderDeviceId|$recipientDeviceId|$ephemeralPublicKeyBase64',
    );
  }
}
