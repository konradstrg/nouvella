import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/e2ee/peer_trust_store.dart';

void main() {
  group('KeyManager Ed25519 identity & signed X25519 prekey contract', () {
    late SecureKeyManager aliceKeyManager;
    late SecureKeyManager bobKeyManager;
    late X25519AesGcmCipherService cipherService;

    setUp(() {
      aliceKeyManager = SecureKeyManager(storage: InMemorySecureStorage());
      bobKeyManager = SecureKeyManager(storage: InMemorySecureStorage());
      cipherService = X25519AesGcmCipherService();
    });

    test('rotates X25519 prekey while keeping Ed25519 identity key stable',
        () async {
      final first = await aliceKeyManager.getOrCreateDeviceKeyPair();
      final reloaded = await aliceKeyManager.loadDeviceKeyPair();

      expect(first.identityPublicKeyBytes.length, equals(32));
      expect(first.preKeyPublicBytes.length, equals(32));
      expect(
        reloaded.identityPublicKeyBase64,
        equals(first.identityPublicKeyBase64),
      );
      expect(reloaded.preKeyPublicBase64, equals(first.preKeyPublicBase64));
      expect(reloaded.keyVersion, equals(1));

      final rotated = await aliceKeyManager.rotateDeviceKeyPair();
      expect(rotated.keyVersion, equals(2));
      expect(
        rotated.identityPublicKeyBase64,
        equals(first.identityPublicKeyBase64),
      );
      expect(rotated.preKeyPublicBase64, isNot(equals(first.preKeyPublicBase64)));
    });

    test('exports verifiable Ed25519-signed prekey bundle and rejects tampering',
        () async {
      final bundle = await aliceKeyManager.exportPublicKeyBundle(
        userId: 'user-alice',
        deviceId: 'device-alice',
      );
      expect(bundle.signedPreKeySignatureBase64, isNotNull);
      expect(await aliceKeyManager.verifyPublicKeyBundle(bundle), isTrue);

      // Tampering with signed_prekey invalidates Ed25519 signature
      final bobKeys = await bobKeyManager.getOrCreateDeviceKeyPair();
      final tampered = PublicKeyBundle(
        userId: bundle.userId,
        deviceId: bundle.deviceId,
        identityPublicKeyBase64: bundle.identityPublicKeyBase64,
        signedPreKeyBase64: bobKeys.preKeyPublicBase64,
        signedPreKeySignatureBase64: bundle.signedPreKeySignatureBase64,
        keyVersion: bundle.keyVersion,
        updatedAt: bundle.updatedAt,
      );
      expect(await aliceKeyManager.verifyPublicKeyBundle(tampered), isFalse);

      // Missing (null) signature must also be rejected
      final unsigned = PublicKeyBundle(
        userId: bundle.userId,
        deviceId: bundle.deviceId,
        identityPublicKeyBase64: bundle.identityPublicKeyBase64,
        signedPreKeyBase64: bundle.signedPreKeyBase64,
        signedPreKeySignatureBase64: null,
        keyVersion: bundle.keyVersion,
        updatedAt: bundle.updatedAt,
      );
      expect(await aliceKeyManager.verifyPublicKeyBundle(unsigned), isFalse);
    });

    test('encrypts and signs v2 envelope and verifies sender identity on decrypt',
        () async {
      final aliceKeys = await aliceKeyManager.getOrCreateDeviceKeyPair();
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
        recipientPublicKeyBase64: bobKeys.preKeyPublicBase64,
        senderKeyPair: aliceKeys,
      );

      expect(envelope.envelopeVersion, equals(EncryptedEnvelope.currentVersion));
      expect(envelope.ciphertextBase64.contains('Brötchen'), isFalse);

      final decrypted = await cipherService.decryptEnvelope(
        envelope: envelope,
        recipientKeyPair: bobKeys,
        expectedSenderIdentityPublicKeyBase64: aliceKeys.identityPublicKeyBase64,
      );

      expect(decrypted.caption, equals(originalPayload.caption));
      expect(decrypted.type, equals(originalPayload.type));
      expect(decrypted.createdAt, equals(originalPayload.createdAt));
    });

    test('rejects v2 envelope when sender identity key does not match expected peer',
        () async {
      final aliceKeys = await aliceKeyManager.getOrCreateDeviceKeyPair();
      final bobKeys = await bobKeyManager.getOrCreateDeviceKeyPair();

      final envelope = await cipherService.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 3, 15),
          caption: 'Spoof test',
        ),
        circleId: 'circle-1',
        senderDeviceId: 'alice-dev',
        recipientDeviceId: 'bob-dev',
        recipientPublicKeyBase64: bobKeys.preKeyPublicBase64,
        senderKeyPair: aliceKeys,
      );

      expect(
        () => cipherService.decryptEnvelope(
          envelope: envelope,
          recipientKeyPair: bobKeys,
          expectedSenderIdentityPublicKeyBase64: bobKeys.identityPublicKeyBase64,
        ),
        throwsA(isA<SignatureVerificationException>()),
      );

      // Omitting expectedSenderIdentityPublicKeyBase64 must also be rejected on v2
      expect(
        () => cipherService.decryptEnvelope(
          envelope: envelope,
          recipientKeyPair: bobKeys,
        ),
        throwsA(isA<SignatureVerificationException>()),
      );
    });

    test('rejects legacy v1 envelopes by default to prevent downgrade attacks',
        () async {
      final bobKeys = await bobKeyManager.getOrCreateDeviceKeyPair();
      final legacyV1Envelope = EncryptedEnvelope(
        id: '11111111-1111-1111-1111-111111111111',
        circleId: 'circle-1',
        senderDeviceId: 'alice-dev',
        recipientDeviceId: 'bob-dev',
        envelopeVersion: EncryptedEnvelope.legacyVersion,
        nonceBase64: base64Encode(List<int>.filled(12, 1)),
        ciphertextBase64: base64Encode(
          utf8.encode(
            jsonEncode(<String, String>{
              'epk': base64Encode(List<int>.filled(32, 2)),
              'ct': base64Encode(List<int>.filled(16, 3)),
              'mac': base64Encode(List<int>.filled(16, 4)),
            }),
          ),
        ),
        expiresAt: DateTime.utc(2026, 3, 22),
        createdAt: DateTime.utc(2026, 3, 15),
      );

      expect(
        () => cipherService.decryptEnvelope(
          envelope: legacyV1Envelope,
          recipientKeyPair: bobKeys,
        ),
        throwsA(isA<EnvelopeFormatException>()),
      );
    });

    test('fails decryption with wrong recipient private key', () async {
      final aliceKeys = await aliceKeyManager.getOrCreateDeviceKeyPair();
      final bobKeys = await bobKeyManager.getOrCreateDeviceKeyPair();

      final envelope = await cipherService.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 3, 15),
          caption: 'Nur für Bob',
        ),
        circleId: 'circle-1',
        senderDeviceId: 'alice-dev',
        recipientDeviceId: 'bob-dev',
        recipientPublicKeyBase64: bobKeys.preKeyPublicBase64,
        senderKeyPair: aliceKeys,
      );

      expect(
        () => cipherService.decryptEnvelope(
          envelope: envelope,
          recipientKeyPair: aliceKeys,
          expectedSenderIdentityPublicKeyBase64: aliceKeys.identityPublicKeyBase64,
        ),
        throwsA(isA<DecryptionFailedException>()),
      );
    });

    test('detects metadata/AAD tampering via Ed25519 signature check', () async {
      final aliceKeys = await aliceKeyManager.getOrCreateDeviceKeyPair();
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
        recipientPublicKeyBase64: bobKeys.preKeyPublicBase64,
        senderKeyPair: aliceKeys,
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
          expectedSenderIdentityPublicKeyBase64: aliceKeys.identityPublicKeyBase64,
        ),
        throwsA(isA<SignatureVerificationException>()),
      );
    });

    test('detects ciphertext bit-flip tampering', () async {
      final aliceKeys = await aliceKeyManager.getOrCreateDeviceKeyPair();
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
        recipientPublicKeyBase64: bobKeys.preKeyPublicBase64,
        senderKeyPair: aliceKeys,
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
          expectedSenderIdentityPublicKeyBase64: aliceKeys.identityPublicKeyBase64,
        ),
        throwsA(isA<SignatureVerificationException>()),
      );
    });

    test('encryptBlob and decryptBlob roundtrip and detect storage tampering',
        () async {
      final data = Uint8List.fromList(utf8.encode('Large encrypted sketch payload'));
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

      // Tampering with circleId (AAD mismatch) must fail
      expect(
        () => cipherService.decryptBlob(
          ciphertextBytes: encrypted.ciphertextBytes,
          reference: encrypted.reference,
          circleId: 'circle-other',
        ),
        throwsA(isA<DecryptionFailedException>()),
      );
    });

    test('PeerTrustStore pins TOFU key, flags key change, and allows approval',
        () async {
      final trustStore = InMemoryPeerTrustStore();
      final firstBundle = await aliceKeyManager.exportPublicKeyBundle(
        userId: 'user-alice',
        deviceId: 'device-alice',
      );

      final eval1 = await trustStore.evaluateAndPin(firstBundle);
      expect(eval1.status, equals(PeerTrustStatus.trustedNew));

      final eval2 = await trustStore.evaluateAndPin(firstBundle);
      expect(eval2.status, equals(PeerTrustStatus.trustedMatching));

      // Simulate key replacement (reinstall or MITM)
      final newIdentityBundle = await bobKeyManager.exportPublicKeyBundle(
        userId: 'user-alice',
        deviceId: 'device-alice',
      );
      final evalChanged = await trustStore.evaluateAndPin(newIdentityBundle);
      expect(evalChanged.status, equals(PeerTrustStatus.keyChanged));
      expect(evalChanged.isTrusted, isFalse);

      // Explicitly accept key change
      await trustStore.acceptKeyChange(newIdentityBundle);
      final evalAfterAccept = await trustStore.evaluateAndPin(newIdentityBundle);
      expect(evalAfterAccept.status, equals(PeerTrustStatus.trustedMatching));
    });
  });
}
