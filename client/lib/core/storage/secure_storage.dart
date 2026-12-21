import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Minimal key-value abstraction for storing private cryptographic keys and
/// sensitive device secrets inside platform keychains (iOS Keychain / Android Keystore).
abstract class SecureStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<void> deleteAll();
}

/// Production adapter backed by [FlutterSecureStorage].
///
/// AUDIT NOTICE:
/// Verify iOS `KeychainAccessibility` (e.g. `first_unlock_this_device` so
/// background widget updates can decrypt without exporting keys to iCloud Backup)
/// and Android EncryptedSharedPreferences/Keystore configuration during security review.
class FlutterSecureStorageAdapter implements SecureStorage {
  FlutterSecureStorageAdapter({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.first_unlock_this_device,
              ),
            );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);

  @override
  Future<void> deleteAll() => _storage.deleteAll();
}

/// In-memory [SecureStorage] implementation for unit tests and local demos.
/// NEVER use this for persisting real user private keys in production.
class InMemorySecureStorage implements SecureStorage {
  final Map<String, String> _store = <String, String>{};

  @override
  Future<String?> read(String key) async => _store[key];

  @override
  Future<void> write(String key, String value) async {
    _store[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _store.remove(key);
  }

  @override
  Future<void> deleteAll() async {
    _store.clear();
  }
}
