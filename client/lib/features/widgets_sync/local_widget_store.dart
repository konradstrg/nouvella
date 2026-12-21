import 'package:nouvella/features/e2ee/encrypted_envelope.dart';

/// Locally decrypted item stored on-device with its expiration timestamp so
/// expired sketches can be pruned automatically.
class StoredWidgetMessage {
  const StoredWidgetMessage({
    required this.messageId,
    required this.circleId,
    required this.senderDeviceId,
    required this.payload,
    required this.receivedAt,
    required this.expiresAt,
  });

  final String messageId;
  final String circleId;
  final String senderDeviceId;
  final DecryptedPayload payload;
  final DateTime receivedAt;
  final DateTime expiresAt;

  bool isExpiredAt(DateTime now) => !expiresAt.isAfter(now);
}

/// Device-local cache of decrypted widget messages with TTL pruning.
///
/// NOTE: For production persistence across app restarts, back this interface
/// with an encrypted local store (e.g. SQLCipher / encrypted file store) and
/// prune on startup + background fetch.
abstract class LocalWidgetStore {
  Future<void> save(StoredWidgetMessage message);
  Future<List<StoredWidgetMessage>> listValid({DateTime? now});
  Future<int> pruneExpired({DateTime? now});
}

class InMemoryLocalWidgetStore implements LocalWidgetStore {
  final Map<String, StoredWidgetMessage> _messages = <String, StoredWidgetMessage>{};

  @override
  Future<void> save(StoredWidgetMessage message) async {
    _messages[message.messageId] = message;
  }

  @override
  Future<List<StoredWidgetMessage>> listValid({DateTime? now}) async {
    final reference = (now ?? DateTime.now()).toUtc();
    final valid = _messages.values
        .where((m) => !m.isExpiredAt(reference))
        .toList(growable: false)
      ..sort((a, b) => b.payload.createdAt.compareTo(a.payload.createdAt));
    return valid;
  }

  @override
  Future<int> pruneExpired({DateTime? now}) async {
    final reference = (now ?? DateTime.now()).toUtc();
    final expiredKeys = _messages.entries
        .where((entry) => entry.value.isExpiredAt(reference))
        .map((entry) => entry.key)
        .toList(growable: false);
    for (final key in expiredKeys) {
      _messages.remove(key);
    }
    return expiredKeys.length;
  }
}
