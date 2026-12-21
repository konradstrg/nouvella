import 'dart:convert';
import 'dart:typed_data';

import 'package:nouvella/features/e2ee/crypto_exceptions.dart';

/// Content types carried inside the decrypted E2EE payload.
enum SketchPayloadType {
  vectorSketch('vector_sketch'),
  pngImage('png_image'),
  textNote('text_note'),
  blobPointer('blob_pointer');

  const SketchPayloadType(this.wireValue);
  final String wireValue;

  static SketchPayloadType fromWire(String value) {
    return SketchPayloadType.values.firstWhere(
      (e) => e.wireValue == value,
      orElse: () => throw EnvelopeFormatException('Unbekannter Payload-Typ: $value'),
    );
  }
}

/// Reference carried inside an encrypted envelope when the full payload was
/// offloaded to the private `encrypted-blobs` Storage bucket.
class EncryptedBlobReference {
  const EncryptedBlobReference({
    required this.storagePath,
    required this.keyBase64,
    required this.nonceBase64,
    required this.macBase64,
  });

  final String storagePath;
  final String keyBase64;
  final String nonceBase64;
  final String macBase64;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'path': storagePath,
        'k': keyBase64,
        'n': nonceBase64,
        'm': macBase64,
      };

  factory EncryptedBlobReference.fromJson(Map<String, dynamic> json) {
    final path = json['path'] as String?;
    final key = json['k'] as String?;
    final nonce = json['n'] as String?;
    final mac = json['m'] as String?;
    if (path == null || key == null || nonce == null || mac == null) {
      throw const EnvelopeFormatException('Unvollständige Blob-Referenz im Payload.');
    }
    return EncryptedBlobReference(
      storagePath: path,
      keyBase64: key,
      nonceBase64: nonce,
      macBase64: mac,
    );
  }
}

/// Plaintext payload structure that ONLY exists locally on sender and recipient devices.
/// It is serialized to UTF-8 JSON before encryption and NEVER sent in plaintext.
class DecryptedPayload {
  const DecryptedPayload({
    required this.type,
    required this.createdAt,
    this.caption,
    this.strokeDocumentJson,
    this.pngBytesBase64,
    this.senderDisplayName,
    this.blobReference,
  });

  final SketchPayloadType type;
  final DateTime createdAt;
  final String? caption;
  final Map<String, dynamic>? strokeDocumentJson;
  final String? pngBytesBase64;
  final String? senderDisplayName;
  final EncryptedBlobReference? blobReference;

  Uint8List toUtf8Bytes() {
    final map = <String, dynamic>{
      'type': type.wireValue,
      'created_at': createdAt.toUtc().toIso8601String(),
      if (caption != null) 'caption': caption,
      if (strokeDocumentJson != null) 'stroke_doc': strokeDocumentJson,
      if (pngBytesBase64 != null) 'png_b64': pngBytesBase64,
      if (senderDisplayName != null) 'sender_name': senderDisplayName,
      if (blobReference != null) 'blob_ref': blobReference!.toJson(),
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(map)));
  }

  factory DecryptedPayload.fromUtf8Bytes(Uint8List bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        throw const EnvelopeFormatException('Entschlüsseltes Payload ist kein JSON-Objekt.');
      }
      final rawType = decoded['type'] as String?;
      final rawCreated = decoded['created_at'] as String?;
      if (rawType == null || rawCreated == null) {
        throw const EnvelopeFormatException('Pflichtfelder type/created_at fehlen im Payload.');
      }
      final rawBlobRef = decoded['blob_ref'];
      return DecryptedPayload(
        type: SketchPayloadType.fromWire(rawType),
        createdAt: DateTime.parse(rawCreated).toUtc(),
        caption: decoded['caption'] as String?,
        strokeDocumentJson: decoded['stroke_doc'] as Map<String, dynamic>?,
        pngBytesBase64: decoded['png_b64'] as String?,
        senderDisplayName: decoded['sender_name'] as String?,
        blobReference: rawBlobRef is Map<String, dynamic>
            ? EncryptedBlobReference.fromJson(rawBlobRef)
            : null,
      );
    } on EnvelopeFormatException {
      rethrow;
    } catch (e) {
      throw EnvelopeFormatException('Fehler beim Parsen des Payloads.', e);
    }
  }
}

/// Wire representation of an E2EE-encrypted message stored in `encrypted_messages`.
///
/// Envelope Version 2 (sender-authenticated AEAD):
/// - `ciphertext` contains Base64-encoded JSON carrying:
///   - `epk`: sender's ephemeral X25519 public key (Base64, 32 B)
///   - `ct`: AES-256-GCM ciphertext bytes (Base64)
///   - `mac`: AES-256-GCM authentication tag (Base64, 16 B)
///   - `sik`: sender's Ed25519 identity public key (Base64, 32 B)
///   - `sig`: Ed25519 signature over the full envelope transcript (Base64, 64 B)
/// - `nonce` is the Base64-encoded 12-byte AES-GCM nonce.
class EncryptedEnvelope {
  const EncryptedEnvelope({
    required this.id,
    required this.circleId,
    required this.senderDeviceId,
    this.recipientDeviceId,
    required this.envelopeVersion,
    required this.nonceBase64,
    required this.ciphertextBase64,
    this.storagePath,
    required this.expiresAt,
    required this.createdAt,
  });

  static const int legacyVersion = 1;
  static const int currentVersion = 2;

  final String id;
  final String circleId;
  final String senderDeviceId;
  final String? recipientDeviceId;
  final int envelopeVersion;
  final String nonceBase64;
  final String ciphertextBase64;
  final String? storagePath;
  final DateTime expiresAt;
  final DateTime createdAt;

  bool isExpiredAt(DateTime now) => !expiresAt.isAfter(now);

  Map<String, dynamic> toMap() => {
        'id': id,
        'circle_id': circleId,
        'sender_device_id': senderDeviceId,
        'recipient_device_id': recipientDeviceId,
        'envelope_version': envelopeVersion,
        'nonce': nonceBase64,
        'ciphertext': ciphertextBase64,
        'storage_path': storagePath,
        'expires_at': expiresAt.toUtc().toIso8601String(),
        'created_at': createdAt.toUtc().toIso8601String(),
      };

  String toJsonString() => jsonEncode(toMap());

  factory EncryptedEnvelope.fromMap(Map<String, dynamic> map) {
    try {
      final id = map['id'] as String?;
      final circleId = map['circle_id'] as String?;
      final senderDeviceId = map['sender_device_id'] as String?;
      final recipientDeviceId = map['recipient_device_id'] as String?;
      final version = map['envelope_version'] as int?;
      final nonce = map['nonce'] as String?;
      final ciphertext = map['ciphertext'] as String?;
      final storagePath = map['storage_path'] as String?;
      final expiresRaw = map['expires_at'] as String?;
      final createdRaw = map['created_at'] as String?;

      if (id == null ||
          id.isEmpty ||
          circleId == null ||
          circleId.isEmpty ||
          senderDeviceId == null ||
          senderDeviceId.isEmpty ||
          version == null ||
          nonce == null ||
          nonce.isEmpty ||
          ciphertext == null ||
          ciphertext.isEmpty ||
          expiresRaw == null ||
          createdRaw == null) {
        throw const EnvelopeFormatException(
          'Pflichtfelder fehlen im EncryptedEnvelope.',
        );
      }

      if (version != legacyVersion && version != currentVersion) {
        throw EnvelopeFormatException(
          'Nicht unterstützte envelope_version: $version (erwartet: $legacyVersion oder $currentVersion).',
        );
      }

      final expiresAt = DateTime.parse(expiresRaw).toUtc();
      final createdAt = DateTime.parse(createdRaw).toUtc();
      if (!expiresAt.isAfter(createdAt)) {
        throw const EnvelopeFormatException(
          'expires_at muss nach created_at liegen.',
        );
      }

      return EncryptedEnvelope(
        id: id,
        circleId: circleId,
        senderDeviceId: senderDeviceId,
        recipientDeviceId: recipientDeviceId,
        envelopeVersion: version,
        nonceBase64: nonce,
        ciphertextBase64: ciphertext,
        storagePath: storagePath,
        expiresAt: expiresAt,
        createdAt: createdAt,
      );
    } on EnvelopeFormatException {
      rethrow;
    } catch (e) {
      throw EnvelopeFormatException('Ungültiges Envelope-Format.', e);
    }
  }

  factory EncryptedEnvelope.fromJsonString(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        throw const EnvelopeFormatException('Envelope JSON ist kein Objekt.');
      }
      return EncryptedEnvelope.fromMap(decoded);
    } on EnvelopeFormatException {
      rethrow;
    } catch (e) {
      throw EnvelopeFormatException('Ungültiges JSON für EncryptedEnvelope.', e);
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EncryptedEnvelope &&
          id == other.id &&
          circleId == other.circleId &&
          senderDeviceId == other.senderDeviceId &&
          recipientDeviceId == other.recipientDeviceId &&
          envelopeVersion == other.envelopeVersion &&
          nonceBase64 == other.nonceBase64 &&
          ciphertextBase64 == other.ciphertextBase64 &&
          storagePath == other.storagePath &&
          expiresAt.toUtc() == other.expiresAt.toUtc() &&
          createdAt.toUtc() == other.createdAt.toUtc();

  @override
  int get hashCode => Object.hash(
        id,
        circleId,
        senderDeviceId,
        recipientDeviceId,
        envelopeVersion,
        nonceBase64,
        ciphertextBase64,
        storagePath,
        expiresAt.toUtc(),
        createdAt.toUtc(),
      );
}
