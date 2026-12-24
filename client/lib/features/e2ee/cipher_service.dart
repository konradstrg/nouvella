import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:nouvella/features/e2ee/circle_key_store.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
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

/// Simple, lightweight E2EE contract using one AES-256-GCM key per circle.
abstract class CipherService {
  /// Encrypts [payload] with the circle's shared 256-bit AES-GCM key.
  Future<EncryptedEnvelope> encryptEnvelope({
    required DecryptedPayload payload,
    required String circleId,
    required String senderDeviceId,
    required Uint8List circleKeyBytes,
    String? messageId,
    String? storagePath,
    Duration ttl = const Duration(days: 7),
  });

  /// Decrypts [envelope] using the circle's shared 256-bit AES-GCM key.
  Future<DecryptedPayload> decryptEnvelope({
    required EncryptedEnvelope envelope,
    required Uint8List circleKeyBytes,
  });

  /// Encrypts large payload bytes with a fresh random 256-bit AES-GCM key
  /// bound to [circleId] and [storagePath] for storage in `encrypted-blobs`.
  Future<EncryptedBlobOutput> encryptBlob({
    required Uint8List plaintextBytes,
    required String circleId,
    required String storagePath,
  });

  /// Decrypts an encrypted blob downloaded from `encrypted-blobs`.
  Future<Uint8List> decryptBlob({
    required Uint8List ciphertextBytes,
    required EncryptedBlobReference reference,
    required String circleId,
  });
}

/// Lightweight circle-key AEAD implementation (AES-256-GCM, 12-byte random nonce,
/// metadata bound via AAD).
class AesGcmCipherService implements CipherService {
  AesGcmCipherService({
    AesGcm? aesGcm,
    Uuid? uuid,
  })  : _aesGcm = aesGcm ?? AesGcm.with256bits(),
        _uuid = uuid ?? const Uuid();

  final AesGcm _aesGcm;
  final Uuid _uuid;

  @override
  Future<EncryptedEnvelope> encryptEnvelope({
    required DecryptedPayload payload,
    required String circleId,
    required String senderDeviceId,
    required Uint8List circleKeyBytes,
    String? messageId,
    String? storagePath,
    Duration ttl = const Duration(days: 7),
  }) async {
    if (ttl <= Duration.zero || ttl > const Duration(days: 30)) {
      throw const CryptoException(
        'TTL muss zwischen 1 Sekunde und 30 Tagen liegen.',
      );
    }
    if (circleKeyBytes.length != CircleKeyStore.keyLengthBytes) {
      throw const CryptoException('Kreis-Schlüssel muss 32 Bytes lang sein.');
    }

    final nonce = _aesGcm.newNonce();
    final aad = _buildEnvelopeAad(
      circleId: circleId,
      senderDeviceId: senderDeviceId,
      storagePath: storagePath,
    );

    final secretBox = await _aesGcm.encrypt(
      payload.toUtf8Bytes(),
      secretKey: SecretKey(circleKeyBytes),
      nonce: nonce,
      aad: aad,
    );

    final wireCipherObj = <String, String>{
      'ct': base64Encode(secretBox.cipherText),
      'mac': base64Encode(secretBox.mac.bytes),
    };

    final now = DateTime.now().toUtc();
    return EncryptedEnvelope(
      id: messageId ?? _uuid.v4(),
      circleId: circleId,
      senderDeviceId: senderDeviceId,
      recipientDeviceId: null,
      envelopeVersion: EncryptedEnvelope.currentVersion,
      nonceBase64: base64Encode(nonce),
      ciphertextBase64: base64Encode(utf8.encode(jsonEncode(wireCipherObj))),
      storagePath: storagePath,
      expiresAt: now.add(ttl),
      createdAt: now,
    );
  }

  @override
  Future<DecryptedPayload> decryptEnvelope({
    required EncryptedEnvelope envelope,
    required Uint8List circleKeyBytes,
  }) async {
    if (envelope.envelopeVersion != EncryptedEnvelope.currentVersion) {
      throw EnvelopeFormatException(
        'Nicht unterstützte Envelope-Version: ${envelope.envelopeVersion}',
      );
    }
    if (circleKeyBytes.length != CircleKeyStore.keyLengthBytes) {
      throw const CryptoException('Kreis-Schlüssel muss 32 Bytes lang sein.');
    }

    final Uint8List nonceBytes;
    final Uint8List cipherBytes;
    final Uint8List macBytes;

    try {
      nonceBytes = Uint8List.fromList(base64Decode(envelope.nonceBase64));
      final decodedJson = utf8.decode(base64Decode(envelope.ciphertextBase64));
      final parsed = jsonDecode(decodedJson);
      if (parsed is! Map<String, dynamic>) {
        throw const EnvelopeFormatException(
          'Ciphertext-Container ist kein JSON-Objekt.',
        );
      }
      cipherBytes = Uint8List.fromList(base64Decode(parsed['ct'] as String));
      macBytes = Uint8List.fromList(base64Decode(parsed['mac'] as String));
    } on EnvelopeFormatException {
      rethrow;
    } catch (e) {
      throw EnvelopeFormatException(
        'Ciphertext-Container konnte nicht dekodiert werden.',
        e,
      );
    }

    if (nonceBytes.length != 12 || macBytes.length != 16) {
      throw const EnvelopeFormatException(
        'Ungültige Länge für Nonce oder Auth-Tag.',
      );
    }

    try {
      final aad = _buildEnvelopeAad(
        circleId: envelope.circleId,
        senderDeviceId: envelope.senderDeviceId,
        storagePath: envelope.storagePath,
      );

      final cleartext = await _aesGcm.decrypt(
        SecretBox(cipherBytes, nonce: nonceBytes, mac: Mac(macBytes)),
        secretKey: SecretKey(circleKeyBytes),
        aad: aad,
      );
      return DecryptedPayload.fromUtf8Bytes(Uint8List.fromList(cleartext));
    } on SecretBoxAuthenticationError catch (e) {
      throw DecryptionFailedException(
        'AEAD-Authentifizierung fehlgeschlagen (falscher Kreis-Schlüssel oder manipulierte Daten).',
        e,
      );
    } on EnvelopeFormatException {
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

  List<int> _buildEnvelopeAad({
    required String circleId,
    required String senderDeviceId,
    String? storagePath,
  }) {
    return utf8.encode(
      'v${EncryptedEnvelope.currentVersion}|$circleId|$senderDeviceId|${storagePath ?? ''}',
    );
  }

  List<int> _buildBlobAad({
    required String circleId,
    required String storagePath,
  }) {
    return utf8.encode(
      'blob|v${EncryptedEnvelope.currentVersion}|$circleId|$storagePath',
    );
  }
}
