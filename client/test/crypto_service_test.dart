import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';

void main() {
  group('KeyManager & CipherService E2EE contract', () {
    late SecureKeyManager aliceKeyManager;
    late SecureKeyManager bobKeyManager;
    late X25519AesGcmCipherService cipherService;

    setUp(() {
      aliceKeyManager = SecureKeyManager(storage: InMemorySecureStorage());
      bobKeyManager = SecureKeyManager(storage: InMemorySecureStorage());
      cipherService = X25519AesGcmCipherService();
    });

    test('generates, persists, and rotates X25519 device keypairs', () async {
      final first = await aliceKeyManager.getOrCreateDeviceKeyPair();
      final reloaded = await aliceKeyManager.loadDeviceKeyPair();

      expect(first.publicKeyBytes.length, equals(32));
      expect(first.privateKeyBytes.length, equals(32));
      expect(reloaded.publicKeyBase64, equals(first.publicKeyBase64));
      expect(reloaded.keyVersion, equals(1));

      final rotated = await aliceKeyManager.rotateDeviceKeyPair();
      expect(rotated.keyVersion, equals(2));
      expect(rotated.publicKeyBase64, isNot(equals(first.publicKeyBase64)));
    });

    test('encrypts and decrypts payload end-to-end without leaking plaintext', () async {
      final bobKeys = await bobKeyManager.getOrCreateDeviceKeyPair();
      final originalPayload = DecryptedPayload(
        type: SketchPayloadType.textNote,
        createdAt: DateTime.utc(2026, 3, 15, 18, 45),
        caption: 'Geheime Familien-Notiz: Brötchen nicht vergessen!',
      );

      final envelope = await cipherService.encryptEnvelope(
        payload: originalPayload,
        circleId: 'circle-family-1',
        senderDeviceId: 'alice-device-1',
        recipientDeviceId: 'bob-device-1',
        recipientPublicKeyBase64: bobKeys.publicKeyBase64,
      );

      // Ciphertext on wire must never contain plaintext substring
      expect(
        envelope.ciphertextBase64.contains('Brötchen'),
        isFalse,
      );

      final decrypted = await cipherService.decryptEnvelope(
        envelope: envelope,
        recipientKeyPair: bobKeys,
      );

      expect(decrypted.caption, equals(originalPayload.caption));
      expect(decrypted.type, equals(originalPayload.type));
      expect(decrypted.createdAt, equals(originalPayload.createdAt));
    });

    test('fails decryption with wrong recipient private key', () async {
      final bobKeys = await bobKeyManager.getOrCreateDeviceKeyPair();
      final eveKeys = await aliceKeyManager.getOrCreateDeviceKeyPair();

      final envelope = await cipherService.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 3, 15),
          caption: 'Nur für Bob',
        ),
        circleId: 'circle-1',
        senderDeviceId: 'alice-dev',
        recipientDeviceId: 'bob-dev',
        recipientPublicKeyBase64: bobKeys.publicKeyBase64,
      );

      expect(
        () => cipherService.decryptEnvelope(
          envelope: envelope,
          recipientKeyPair: eveKeys,
        ),
        throwsA(isA<DecryptionFailedException>()),
      );
    });

    test('detects AAD tampering when circleId is altered in transit', () async {
      final bobKeys = await bobKeyManager.getOrCreateDeviceKeyPair();

      final envelope = await cipherService.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 3, 15),
          caption: 'AAD Test',
        ),
        circleId: 'circle-original',
        senderDeviceId: 'alice-dev',
        recipientDeviceId: 'bob-dev',
        recipientPublicKeyBase64: bobKeys.publicKeyBase64,
      );

      final tampered = EncryptedEnvelope(
        id: envelope.id,
        circleId: 'circle-tampered',
        senderDeviceId: envelope.senderDeviceId,
        recipientDeviceId: envelope.recipientDeviceId,
        envelopeVersion: envelope.envelopeVersion,
        nonceBase64: envelope.nonceBase64,
        ciphertextBase64: envelope.ciphertextBase64,
        expiresAt: envelope.expiresAt,
        createdAt: envelope.createdAt,
      );

      expect(
        () => cipherService.decryptEnvelope(
          envelope: tampered,
          recipientKeyPair: bobKeys,
        ),
        throwsA(isA<DecryptionFailedException>()),
      );
    });

    test('detects ciphertext bit-flip tampering', () async {
      final bobKeys = await bobKeyManager.getOrCreateDeviceKeyPair();

      final envelope = await cipherService.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 3, 15),
          caption: 'Integrity Test',
        ),
        circleId: 'circle-1',
        senderDeviceId: 'alice-dev',
        recipientDeviceId: 'bob-dev',
        recipientPublicKeyBase64: bobKeys.publicKeyBase64,
      );

      final wireMap = jsonDecode(
        utf8.decode(base64Decode(envelope.ciphertextBase64)),
      ) as Map<String, dynamic>;
      final ctBytes = base64Decode(wireMap['ct'] as String);
      ctBytes[0] ^= 0xFF;
      wireMap['ct'] = base64Encode(ctBytes);

      final tampered = EncryptedEnvelope(
        id: envelope.id,
        circleId: envelope.circleId,
        senderDeviceId: envelope.senderDeviceId,
        recipientDeviceId: envelope.recipientDeviceId,
        envelopeVersion: envelope.envelopeVersion,
        nonceBase64: envelope.nonceBase64,
        ciphertextBase64: base64Encode(utf8.encode(jsonEncode(wireMap))),
        expiresAt: envelope.expiresAt,
        createdAt: envelope.createdAt,
      );

      expect(
        () => cipherService.decryptEnvelope(
          envelope: tampered,
          recipientKeyPair: bobKeys,
        ),
        throwsA(isA<DecryptionFailedException>()),
      );
    });
  });
}
