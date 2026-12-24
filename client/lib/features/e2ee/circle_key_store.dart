import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';

/// Manages one symmetric 256-bit AES-GCM key per circle inside device-local
/// [SecureStorage].
///
/// Circle keys are created locally and shared only out-of-band inside circle
/// invite tokens (`CODE#<key>`). They are NEVER uploaded to the relay server.
abstract class CircleKeyStore {
  Future<Uint8List> generateAndSaveKey(String circleId);
  Future<void> saveKey(String circleId, Uint8List keyBytes);
  Future<Uint8List?> getKey(String circleId);
  Future<Uint8List> getOrCreateKey(String circleId);
  Future<void> deleteKey(String circleId);

  static const int keyLengthBytes = 32;

  /// Encodes a 32-byte key as compact, URL-safe Base64 without padding.
  static String encodeKey(Uint8List keyBytes) {
    if (keyBytes.length != keyLengthBytes) {
      throw const CryptoException('Kreis-Schlüssel muss 32 Bytes lang sein.');
    }
    return base64UrlEncode(keyBytes).replaceAll('=', '');
  }

  /// Decodes a Base64Url-encoded 32-byte circle key.
  static Uint8List decodeKey(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const CryptoException('Kreis-Schlüssel darf nicht leer sein.');
    }
    try {
      final normalized = base64Url.normalize(trimmed);
      final bytes = Uint8List.fromList(base64Url.decode(normalized));
      if (bytes.length != keyLengthBytes) {
        throw const CryptoException(
          'Ungültige Schlüssellänge (erwartet: 32 Bytes).',
        );
      }
      return bytes;
    } on CryptoException {
      rethrow;
    } catch (e) {
      throw CryptoException('Kreis-Schlüssel konnte nicht dekodiert werden.', e);
    }
  }

  static Uint8List generateRandomKey() {
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(keyLengthBytes, (_) => random.nextInt(256)),
    );
  }
}

/// Production [CircleKeyStore] backed by platform Keychain/Keystore via [SecureStorage].
class SecureCircleKeyStore implements CircleKeyStore {
  SecureCircleKeyStore({required this._storage});

  static const String _keyPrefix = 'e2ee_circle_key_v1_';

  final SecureStorage _storage;

  String _storageKey(String circleId) => '$_keyPrefix$circleId';

  @override
  Future<Uint8List> generateAndSaveKey(String circleId) async {
    final key = CircleKeyStore.generateRandomKey();
    await saveKey(circleId, key);
    return key;
  }

  @override
  Future<void> saveKey(String circleId, Uint8List keyBytes) async {
    final encoded = CircleKeyStore.encodeKey(keyBytes);
    await _storage.write(_storageKey(circleId), encoded);
  }

  @override
  Future<Uint8List?> getKey(String circleId) async {
    final encoded = await _storage.read(_storageKey(circleId));
    if (encoded == null || encoded.isEmpty) return null;
    return CircleKeyStore.decodeKey(encoded);
  }

  @override
  Future<Uint8List> getOrCreateKey(String circleId) async {
    final existing = await getKey(circleId);
    if (existing != null) return existing;
    return generateAndSaveKey(circleId);
  }

  @override
  Future<void> deleteKey(String circleId) =>
      _storage.delete(_storageKey(circleId));
}

/// In-memory [CircleKeyStore] for unit/widget tests.
class InMemoryCircleKeyStore implements CircleKeyStore {
  final Map<String, Uint8List> _keys = <String, Uint8List>{};

  @override
  Future<Uint8List> generateAndSaveKey(String circleId) async {
    final key = CircleKeyStore.generateRandomKey();
    _keys[circleId] = key;
    return key;
  }

  @override
  Future<void> saveKey(String circleId, Uint8List keyBytes) async {
    if (keyBytes.length != CircleKeyStore.keyLengthBytes) {
      throw const CryptoException('Kreis-Schlüssel muss 32 Bytes lang sein.');
    }
    _keys[circleId] = Uint8List.fromList(keyBytes);
  }

  @override
  Future<Uint8List?> getKey(String circleId) async {
    final bytes = _keys[circleId];
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  @override
  Future<Uint8List> getOrCreateKey(String circleId) async {
    final existing = await getKey(circleId);
    if (existing != null) return existing;
    return generateAndSaveKey(circleId);
  }

  @override
  Future<void> deleteKey(String circleId) async {
    _keys.remove(circleId);
  }
}
