import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/circle_key_store.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';

void main() {
  group('CircleKeyStore and AesGcmCipherService', () {
    late SecureCircleKeyStore keyStore;
    late AesGcmCipherService cipherService;

    setUp(() {
      keyStore = SecureCircleKeyStore(storage: InMemorySecureStorage());
      cipherService = AesGcmCipherService();
    });

    test('generates, persists, encodes/decodes, and deletes 32-byte circle keys',
        () async {
      expect(await keyStore.getKey('circle-1'), isNull);

      final generated = await keyStore.generateAndSaveKey('circle-1');
      expect(generated.length, equals(32));

      final loaded = await keyStore.getKey('circle-1');
      expect(loaded, equals(generated));

      final encoded = CircleKeyStore.encodeKey(generated);
      expect(encoded.contains('='), isFalse);
      expect(CircleKeyStore.decodeKey(encoded), equals(generated));

      await keyStore.deleteKey('circle-1');
      expect(await keyStore.getKey('circle-1'), isNull);
    });

    test('rejects invalid encoded keys', () {
      expect(
        () => CircleKeyStore.decodeKey(''),
        throwsA(isA<CryptoException>()),
      );
      expect(
        () => CircleKeyStore.decodeKey('dG9vLXNob3J0'),
        throwsA(isA<CryptoException>()),
      );
    });

    test('encrypts and decrypts v3 envelope with shared circle AES-256-GCM key',
        () async {
      final circleKey = await keyStore.generateAndSaveKey('circle-family-1');
      final originalPayload = DecryptedPayload(
        type: SketchPayloadType.textNote,
        createdAt: DateTime.utc(2026, 3, 15, 18, 45),
        caption: 'Geheime Familien-Notiz: Brötchen nicht vergessen!',
      );

      final envelope = await cipherService.encryptEnvelope(
        payload: originalPayload,
        circleId: 'circle-family-1',
        senderDeviceId: 'alice-device-1',
        circleKeyBytes: circleKey,
      );

      expect(envelope.envelopeVersion, equals(EncryptedEnvelope.currentVersion));
      expect(envelope.recipientDeviceId, isNull);
      expect(envelope.ciphertextBase64.contains('Brötchen'), isFalse);

      final decrypted = await cipherService.decryptEnvelope(
        envelope: envelope,
        circleKeyBytes: circleKey,
      );

      expect(decrypted.caption, equals(originalPayload.caption));
      expect(decrypted.type, equals(originalPayload.type));
      expect(decrypted.createdAt, equals(originalPayload.createdAt));
    });

    test('fails decryption with wrong circle key', () async {
      final keyA = await keyStore.generateAndSaveKey('circle-a');
      final keyB = await keyStore.generateAndSaveKey('circle-b');

      final envelope = await cipherService.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 3, 15),
          caption: 'Nur für Kreis A',
        ),
        circleId: 'circle-a',
        senderDeviceId: 'alice-dev',
        circleKeyBytes: keyA,
      );

      expect(
        () => cipherService.decryptEnvelope(
          envelope: envelope,
          circleKeyBytes: keyB,
        ),
        throwsA(isA<DecryptionFailedException>()),
      );
    });

    test('detects metadata/AAD tampering on circleId', () async {
      final key = await keyStore.generateAndSaveKey('circle-original');

      final envelope = await cipherService.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 3, 15),
          caption: 'AAD Test',
        ),
        circleId: 'circle-original',
        senderDeviceId: 'alice-dev',
        circleKeyBytes: key,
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
          circleKeyBytes: key,
        ),
        throwsA(isA<DecryptionFailedException>()),
      );
    });

    test('detects ciphertext bit-flip tampering', () async {
      final key = await keyStore.generateAndSaveKey('circle-1');

      final envelope = await cipherService.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 3, 15),
          caption: 'Integrity Test',
        ),
        circleId: 'circle-1',
        senderDeviceId: 'alice-dev',
        circleKeyBytes: key,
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
          circleKeyBytes: key,
        ),
        throwsA(isA<DecryptionFailedException>()),
      );
    });

    test('encryptBlob and decryptBlob roundtrip and detect storage tampering',
        () async {
      final data =
          Uint8List.fromList(utf8.encode('Large encrypted sketch payload'));
      const path = 'circle-1/msg-1.bin';

      final encrypted = await cipherService.encryptBlob(
        plaintextBytes: data,
        circleId: 'circle-1',
        storagePath: path,
      );

      final decrypted = await cipherService.decryptBlob(
        ciphertextBytes: encrypted.ciphertextBytes,
        reference: encrypted.reference,
        circleId: 'circle-1',
      );
      expect(decrypted, equals(data));

      expect(
        () => cipherService.decryptBlob(
          ciphertextBytes: encrypted.ciphertextBytes,
          reference: encrypted.reference,
          circleId: 'circle-other',
        ),
        throwsA(isA<DecryptionFailedException>()),
      );
    });
  });
}
