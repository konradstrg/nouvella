import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';

void main() {
  group('EncryptedEnvelope serialization', () {
    final createdAt = DateTime.utc(2026, 1, 10, 12, 0, 0);
    final expiresAt = createdAt.add(const Duration(days: 7));

    EncryptedEnvelope buildSample({
      String? recipientDeviceId = 'device-recipient-1',
      String? storagePath,
    }) {
      return EncryptedEnvelope(
        id: '11111111-1111-1111-1111-111111111111',
        circleId: '22222222-2222-2222-2222-222222222222',
        senderDeviceId: '33333333-3333-3333-3333-333333333333',
        recipientDeviceId: recipientDeviceId,
        envelopeVersion: EncryptedEnvelope.currentVersion,
        nonceBase64: base64Encode(List<int>.filled(12, 7)),
        ciphertextBase64: base64Encode(utf8.encode('{"epk":"a","ct":"b","mac":"c"}')),
        storagePath: storagePath,
        expiresAt: expiresAt,
        createdAt: createdAt,
      );
    }

    test('roundtrips to and from JSON string without data loss', () {
      final original = buildSample(
        storagePath:
            '22222222-2222-2222-2222-222222222222/11111111-1111-1111-1111-111111111111.bin',
      );
      final encoded = original.toJsonString();
      final decoded = EncryptedEnvelope.fromJsonString(encoded);

      expect(decoded, equals(original));
      expect(decoded.storagePath, equals(original.storagePath));
    });

    test('supports nullable recipient_device_id for group envelopes', () {
      final groupEnvelope = buildSample(recipientDeviceId: null);
      final decoded = EncryptedEnvelope.fromMap(groupEnvelope.toMap());

      expect(decoded.recipientDeviceId, isNull);
      expect(decoded, equals(groupEnvelope));
    });

    test('rejects unsupported envelope_version', () {
      final map = buildSample().toMap()..['envelope_version'] = 99;
      expect(
        () => EncryptedEnvelope.fromMap(map),
        throwsA(isA<EnvelopeFormatException>()),
      );
    });

    test('rejects envelopes where expires_at is not after created_at', () {
      final map = buildSample().toMap()
        ..['expires_at'] = createdAt.toIso8601String();
      expect(
        () => EncryptedEnvelope.fromMap(map),
        throwsA(isA<EnvelopeFormatException>()),
      );
    });

    test('correctly evaluates TTL expiration', () {
      final envelope = buildSample();
      expect(envelope.isExpiredAt(createdAt.add(const Duration(days: 1))), isFalse);
      expect(envelope.isExpiredAt(expiresAt), isTrue);
      expect(envelope.isExpiredAt(expiresAt.add(const Duration(seconds: 1))), isTrue);
    });
  });

  group('DecryptedPayload serialization', () {
    test('roundtrips vector sketch payload with caption', () {
      final payload = DecryptedPayload(
        type: SketchPayloadType.vectorSketch,
        createdAt: DateTime.utc(2026, 2, 1, 9, 30),
        caption: 'Guten Morgen!',
        strokeDocumentJson: <String, dynamic>{
          'v': 1,
          'bg': 0xFFFFFBF2,
          'strokes': <dynamic>[],
        },
        senderDisplayName: 'Alex',
      );

      final bytes = payload.toUtf8Bytes();
      final decoded = DecryptedPayload.fromUtf8Bytes(bytes);

      expect(decoded.type, equals(SketchPayloadType.vectorSketch));
      expect(decoded.caption, equals('Guten Morgen!'));
      expect(decoded.senderDisplayName, equals('Alex'));
      expect(decoded.strokeDocumentJson?['v'], equals(1));
    });
  });
}
