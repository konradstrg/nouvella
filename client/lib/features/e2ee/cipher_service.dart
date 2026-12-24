import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:uuid/uuid.dart';

/// Encrypted binary blob produced for uploading to the private
/// `encrypted-blobs` Storage bucket.
class EncryptedBlobOutput {
  const EncryptedBlobOutput({
    required this.ciphertextBytes,
    required this.reference,
  });

  final Uint8List ciphertextBytes;
  final EncryptedBlobReference reference;
}

/// Cryptographic contract for encrypting, signing, and decrypting widget
/// envelopes as well as offloaded encrypted storage blobs.
abstract class CipherService {
  /// Encrypts [payload] for [recipientPublicKeyBase64] and wraps it in a v2
  /// [EncryptedEnvelope].
  ///
  /// When [senderKeyPair] is provided (recommended & default in app), the full
  /// authenticated envelope transcript is signed with the sender's Ed25519
  /// identity key (v2).
  Future<EncryptedEnvelope> encryptEnvelope({
    required DecryptedPayload payload,
    required String circleId,
    required String senderDeviceId,
    required String recipientDeviceId,
    required String recipientPublicKeyBase64,
    required LocalDeviceKeyPair senderKeyPair,
    String? messageId,
    String? storagePath,
    Duration ttl = const Duration(days: 7),
  });

  /// Verifies sender Ed25519 signature (for v2 envelopes) and decrypts
  /// [envelope] using [recipientKeyPair].
  ///
  /// For v2 envelopes, [expectedSenderIdentityPublicKeyBase64] MUST be provided
  /// and match the envelope's signer or [SignatureVerificationException] is
  /// thrown. Legacy v1 envelopes are rejected by default ([allowLegacyV1] =
  /// `false`) to prevent downgrade attacks.
  Future<DecryptedPayload> decryptEnvelope({
    required EncryptedEnvelope envelope,
    required LocalDeviceKeyPair recipientKeyPair,
    String? expectedSenderIdentityPublicKeyBase64,
    bool allowLegacyV1 = false,
  });

  /// Encrypts arbitrary payload bytes with a fresh random 256-bit AES-GCM key
  /// bound to [circleId] and [storagePath] for storage in `encrypted-blobs`.
  Future<EncryptedBlobOutput> encryptBlob({
    required Uint8List plaintextBytes,
    required String circleId,
    required String storagePath,
  });

  /// Decrypts an encrypted blob downloaded from `encrypted-blobs` using the
  /// key material recovered from the decrypted [EncryptedEnvelope].
  Future<Uint8List> decryptBlob({
    required Uint8List ciphertextBytes,
    required EncryptedBlobReference reference,
    required String circleId,
  });
}

/// Hardened v2 E2EE implementation:
/// - Key Agreement: Ephemeral X25519 x Recipient Static X25519 Prekey
/// - KDF: HKDF-SHA256 (domain-separated per envelope version)
/// - AEAD: AES-256-GCM (12-byte random nonce, 128-bit auth tag)
/// - AAD: `v{version}|{circleId}|{senderDeviceId}|{recipientDeviceId}|{epkB64}|{storagePath}`
/// - Sender Auth (v2): Ed25519 Encrypt-then-Sign over full metadata + ciphertext + MAC
///
/// AUDIT / REMAINING LIMITATIONS (see `docs/e2ee-threat-model.md`):
/// - No post-compromise ratcheting (Double Ratchet / MLS) yet.
/// - Pure-Dart buffers cannot guarantee constant-time memory zeroization;
///   evaluate `flutter_rust_bridge` + `libsodium` / `openmls` before formal audit.
class X25519AesGcmCipherService implements CipherService {
  X25519AesGcmCipherService({
    X25519? x25519,
    Ed25519? ed25519,
    AesGcm? aesGcm,
    Hkdf? hkdf,
    Uuid? uuid,
  })  : _x25519 = x25519 ?? X25519(),
        _ed25519 = ed25519 ?? Ed25519(),
        _aesGcm = aesGcm ?? AesGcm.with256bits(),
        _hkdf = hkdf ?? Hkdf(hmac: Hmac.sha256(), outputLength: 32),
        _uuid = uuid ?? const Uuid();

  static const String _hkdfInfoV1 = 'widgetsketch.e2ee.envelope.v1';
  static const String _hkdfInfoV2 = 'widgetsketch.e2ee.envelope.v2';

  final X25519 _x25519;
  final Ed25519 _ed25519;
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
    required LocalDeviceKeyPair senderKeyPair,
    String? messageId,
    String? storagePath,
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
      info: utf8.encode(_hkdfInfoV2),
    );

    // 4. Encrypt plaintext with AES-256-GCM + AAD binding
    final nonce = _aesGcm.newNonce();
    final nonceBase64 = base64Encode(nonce);
    final aad = _buildAad(
      version: EncryptedEnvelope.currentVersion,
      circleId: circleId,
      senderDeviceId: senderDeviceId,
      recipientDeviceId: recipientDeviceId,
      ephemeralPublicKeyBase64: ephemeralPubBase64,
      storagePath: storagePath,
    );

    final secretBox = await _aesGcm.encrypt(
      payload.toUtf8Bytes(),
      secretKey: contentKey,
      nonce: nonce,
      aad: aad,
    );

    final ctBase64 = base64Encode(secretBox.cipherText);
    final macBase64 = base64Encode(secretBox.mac.bytes);

    // 5. Ed25519 Encrypt-then-Sign over the full envelope transcript
    final senderIdentityPubBase64 = senderKeyPair.identityPublicKeyBase64;
    final transcript = _buildSignatureTranscript(
      version: EncryptedEnvelope.currentVersion,
      circleId: circleId,
      senderDeviceId: senderDeviceId,
      recipientDeviceId: recipientDeviceId,
      ephemeralPublicKeyBase64: ephemeralPubBase64,
      nonceBase64: nonceBase64,
      cipherTextBase64: ctBase64,
      macBase64: macBase64,
      storagePath: storagePath,
    );

    final senderEdKeyPair = SimpleKeyPairData(
      senderKeyPair.identityPrivateKeyBytes,
      publicKey: SimplePublicKey(
        senderKeyPair.identityPublicKeyBytes,
        type: KeyPairType.ed25519,
      ),
      type: KeyPairType.ed25519,
    );
    final signature = await _ed25519.sign(transcript, keyPair: senderEdKeyPair);

    final wireCipherObj = <String, dynamic>{
      'epk': ephemeralPubBase64,
      'ct': ctBase64,
      'mac': macBase64,
      'sik': senderIdentityPubBase64,
      'sig': base64Encode(signature.bytes),
    };

    final now = DateTime.now().toUtc();
    return EncryptedEnvelope(
      id: messageId ?? _uuid.v4(),
      circleId: circleId,
      senderDeviceId: senderDeviceId,
      recipientDeviceId: recipientDeviceId,
      envelopeVersion: EncryptedEnvelope.currentVersion,
      nonceBase64: nonceBase64,
      ciphertextBase64: base64Encode(utf8.encode(jsonEncode(wireCipherObj))),
      storagePath: storagePath,
      expiresAt: now.add(ttl),
      createdAt: now,
    );
  }

  @override
  Future<DecryptedPayload> decryptEnvelope({
    required EncryptedEnvelope envelope,
    required LocalDeviceKeyPair recipientKeyPair,
    String? expectedSenderIdentityPublicKeyBase64,
    bool allowLegacyV1 = false,
  }) async {
    final version = envelope.envelopeVersion;
    if (version != EncryptedEnvelope.currentVersion &&
        !(allowLegacyV1 && version == EncryptedEnvelope.legacyVersion)) {
      throw EnvelopeFormatException(
        'Nicht unterstützte Envelope-Version: $version',
      );
    }

    final Map<String, dynamic> wireCipherObj;
    final Uint8List nonceBytes;
    final Uint8List epkBytes;
    final Uint8List cipherBytes;
    final Uint8List macBytes;
    final String epkBase64;
    final String ctBase64;
    final String macBase64;

    try {
      nonceBytes = Uint8List.fromList(base64Decode(envelope.nonceBase64));
      final decodedJson = utf8.decode(base64Decode(envelope.ciphertextBase64));
      final parsed = jsonDecode(decodedJson);
      if (parsed is! Map<String, dynamic>) {
        throw const EnvelopeFormatException('Ciphertext-Container ist kein JSON-Objekt.');
      }
      wireCipherObj = parsed;
      epkBase64 = wireCipherObj['epk'] as String;
      ctBase64 = wireCipherObj['ct'] as String;
      macBase64 = wireCipherObj['mac'] as String;
      epkBytes = Uint8List.fromList(base64Decode(epkBase64));
      cipherBytes = Uint8List.fromList(base64Decode(ctBase64));
      macBytes = Uint8List.fromList(base64Decode(macBase64));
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

    // For v2 envelopes, verify Ed25519 sender signature BEFORE decryption
    if (version == EncryptedEnvelope.currentVersion) {
      if (expectedSenderIdentityPublicKeyBase64 == null ||
          expectedSenderIdentityPublicKeyBase64.isEmpty) {
        throw const SignatureVerificationException(
          'Erwarteter Absender-Identitätsschlüssel fehlt für v2-Signaturprüfung.',
        );
      }
      final sikBase64 = wireCipherObj['sik'] as String?;
      final sigBase64 = wireCipherObj['sig'] as String?;
      if (sikBase64 == null || sigBase64 == null) {
        throw const SignatureVerificationException(
          'Fehlende Absender-Signatur (sik/sig) im v2-Envelope.',
        );
      }
      if (sikBase64 != expectedSenderIdentityPublicKeyBase64) {
        throw const SignatureVerificationException(
          'Absender-Identitätsschlüssel im Envelope stimmt nicht mit dem erwarteten Key-Bundle überein.',
        );
      }

      final Uint8List sikBytes;
      final Uint8List sigBytes;
      try {
        sikBytes = Uint8List.fromList(base64Decode(sikBase64));
        sigBytes = Uint8List.fromList(base64Decode(sigBase64));
      } catch (e) {
        throw SignatureVerificationException(
          'Ungültiges Base64 in Absender-Signatur.',
          e,
        );
      }
      if (sikBytes.length != 32 || sigBytes.length != 64) {
        throw const SignatureVerificationException(
          'Ungültige Länge für Ed25519-Identitätsschlüssel oder Signatur.',
        );
      }

      final transcript = _buildSignatureTranscript(
        version: version,
        circleId: envelope.circleId,
        senderDeviceId: envelope.senderDeviceId,
        recipientDeviceId: envelope.recipientDeviceId ?? '',
        ephemeralPublicKeyBase64: epkBase64,
        nonceBase64: envelope.nonceBase64,
        cipherTextBase64: ctBase64,
        macBase64: macBase64,
        storagePath: envelope.storagePath,
      );

      final verified = await _ed25519.verify(
        transcript,
        signature: Signature(
          sigBytes,
          publicKey: SimplePublicKey(sikBytes, type: KeyPairType.ed25519),
        ),
      );
      if (!verified) {
        throw const SignatureVerificationException(
          'Ed25519-Absendersignatur ungültig (manipuliertes oder gefälschtes Envelope).',
        );
      }
    }

    try {
      final recipientKeyPairData = SimpleKeyPairData(
        recipientKeyPair.preKeyPrivateBytes,
        publicKey: SimplePublicKey(
          recipientKeyPair.preKeyPublicBytes,
          type: KeyPairType.x25519,
        ),
        type: KeyPairType.x25519,
      );

      final sharedSecret = await _x25519.sharedSecretKey(
        keyPair: recipientKeyPairData,
        remotePublicKey: SimplePublicKey(epkBytes, type: KeyPairType.x25519),
      );

      final salt = <int>[...epkBytes, ...recipientKeyPair.preKeyPublicBytes];
      final hkdfInfo = version == EncryptedEnvelope.currentVersion
          ? _hkdfInfoV2
          : _hkdfInfoV1;
      final contentKey = await _hkdf.deriveKey(
        secretKey: sharedSecret,
        nonce: salt,
        info: utf8.encode(hkdfInfo),
      );

      final aad = _buildAad(
        version: version,
        circleId: envelope.circleId,
        senderDeviceId: envelope.senderDeviceId,
        recipientDeviceId: envelope.recipientDeviceId ?? '',
        ephemeralPublicKeyBase64: epkBase64,
        storagePath: version == EncryptedEnvelope.currentVersion
            ? envelope.storagePath
            : null,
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
    } on SignatureVerificationException {
      rethrow;
    } catch (e) {
      throw DecryptionFailedException('Entschlüsselung fehlgeschlagen.', e);
    }
  }

  @override
  Future<EncryptedBlobOutput> encryptBlob({
    required Uint8List plaintextBytes,
    required String circleId,
    required String storagePath,
  }) async {
    final secretKey = await _aesGcm.newSecretKey();
    final keyBytes = await secretKey.extractBytes();
    final nonce = _aesGcm.newNonce();
    final aad = _buildBlobAad(circleId: circleId, storagePath: storagePath);

    final box = await _aesGcm.encrypt(
      plaintextBytes,
      secretKey: secretKey,
      nonce: nonce,
      aad: aad,
    );

    return EncryptedBlobOutput(
      ciphertextBytes: Uint8List.fromList(box.cipherText),
      reference: EncryptedBlobReference(
        storagePath: storagePath,
        keyBase64: base64Encode(keyBytes),
        nonceBase64: base64Encode(box.nonce),
        macBase64: base64Encode(box.mac.bytes),
      ),
    );
  }

  @override
  Future<Uint8List> decryptBlob({
    required Uint8List ciphertextBytes,
    required EncryptedBlobReference reference,
    required String circleId,
  }) async {
    try {
      final keyBytes = base64Decode(reference.keyBase64);
      final nonceBytes = base64Decode(reference.nonceBase64);
      final macBytes = base64Decode(reference.macBase64);
      if (keyBytes.length != 32 ||
          nonceBytes.length != 12 ||
          macBytes.length != 16) {
        throw const DecryptionFailedException(
          'Ungültige Schlüssel-, Nonce- oder MAC-Länge in der Blob-Referenz.',
        );
      }
      final aad = _buildBlobAad(
        circleId: circleId,
        storagePath: reference.storagePath,
      );

      final cleartext = await _aesGcm.decrypt(
        SecretBox(ciphertextBytes, nonce: nonceBytes, mac: Mac(macBytes)),
        secretKey: SecretKey(keyBytes),
        aad: aad,
      );
      return Uint8List.fromList(cleartext);
    } on DecryptionFailedException {
      rethrow;
    } on SecretBoxAuthenticationError catch (e) {
      throw DecryptionFailedException(
        'Blob-Authentifizierung fehlgeschlagen (manipulierter Storage-Blob).',
        e,
      );
    } catch (e) {
      throw DecryptionFailedException('Blob-Entschlüsselung fehlgeschlagen.', e);
    }
  }

  List<int> _buildAad({
    required int version,
    required String circleId,
    required String senderDeviceId,
    required String recipientDeviceId,
    required String ephemeralPublicKeyBase64,
    String? storagePath,
  }) {
    if (version == EncryptedEnvelope.legacyVersion) {
      return utf8.encode(
        'v$version|$circleId|$senderDeviceId|$recipientDeviceId|$ephemeralPublicKeyBase64',
      );
    }
    return utf8.encode(
      'v$version|$circleId|$senderDeviceId|$recipientDeviceId|$ephemeralPublicKeyBase64|${storagePath ?? ''}',
    );
  }

  List<int> _buildSignatureTranscript({
    required int version,
    required String circleId,
    required String senderDeviceId,
    required String recipientDeviceId,
    required String ephemeralPublicKeyBase64,
    required String nonceBase64,
    required String cipherTextBase64,
    required String macBase64,
    String? storagePath,
  }) {
    return utf8.encode(
      'sig|v$version|$circleId|$senderDeviceId|$recipientDeviceId|'
      '$ephemeralPublicKeyBase64|$nonceBase64|$cipherTextBase64|$macBase64|${storagePath ?? ''}',
    );
  }

  List<int> _buildBlobAad({
    required String circleId,
    required String storagePath,
  }) {
    return utf8.encode('blob|v2|$circleId|$storagePath');
  }
}
