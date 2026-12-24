import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:path_provider/path_provider.dart';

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

  Map<String, dynamic> toJson() => <String, dynamic>{
        'message_id': messageId,
        'circle_id': circleId,
        'sender_device_id': senderDeviceId,
        'payload_b64': base64Encode(payload.toUtf8Bytes()),
        'received_at': receivedAt.toUtc().toIso8601String(),
        'expires_at': expiresAt.toUtc().toIso8601String(),
      };

  factory StoredWidgetMessage.fromJson(Map<String, dynamic> json) {
    final payloadBytes = Uint8List.fromList(
      base64Decode(json['payload_b64'] as String),
    );
    return StoredWidgetMessage(
      messageId: json['message_id'] as String,
      circleId: json['circle_id'] as String,
      senderDeviceId: json['sender_device_id'] as String,
      payload: DecryptedPayload.fromUtf8Bytes(payloadBytes),
      receivedAt: DateTime.parse(json['received_at'] as String).toUtc(),
      expiresAt: DateTime.parse(json['expires_at'] as String).toUtc(),
    );
  }
}

/// Device-local cache of decrypted widget messages with TTL pruning.
abstract class LocalWidgetStore {
  Future<bool> contains(String messageId);
  Future<void> save(StoredWidgetMessage message);
  Future<void> saveAll(Iterable<StoredWidgetMessage> messages);
  Future<List<StoredWidgetMessage>> listValid({DateTime? now});
  Future<int> pruneExpired({DateTime? now});
  Future<void> clear();
}

/// In-memory [LocalWidgetStore] for unit tests and Flutter Web fallback.
class InMemoryLocalWidgetStore implements LocalWidgetStore {
  final Map<String, StoredWidgetMessage> _messages =
      <String, StoredWidgetMessage>{};

  @override
  Future<bool> contains(String messageId) async =>
      _messages.containsKey(messageId);

  @override
  Future<void> save(StoredWidgetMessage message) async {
    _messages[message.messageId] = message;
  }

  @override
  Future<void> saveAll(Iterable<StoredWidgetMessage> messages) async {
    for (final message in messages) {
      _messages[message.messageId] = message;
    }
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

  @override
  Future<void> clear() async {
    _messages.clear();
  }
}

/// File-backed [LocalWidgetStore] storing decrypted widget messages inside the
/// app's private application support directory so sketches survive app restarts
/// and expired entries are automatically pruned.
///
/// All mutating operations are serialized through an internal async lock so
/// concurrent realtime syncs cannot race on the temporary flush file.
///
/// NOTE(audit): Consider wrapping the persisted JSON file with an additional
/// Keychain/Keystore-backed symmetric file key on platforms without full-disk
/// per-app encryption guarantees.
class FileLocalWidgetStore implements LocalWidgetStore {
  FileLocalWidgetStore({
    Future<Directory> Function()? directoryProvider,
    this.fileName = 'widgetsketch_inbox_v1.json',
  }) : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _directoryProvider;
  final String fileName;

  bool _loaded = false;
  Future<void>? _loadFuture;
  Future<void> _opQueue = Future<void>.value();
  final Map<String, StoredWidgetMessage> _cache =
      <String, StoredWidgetMessage>{};

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _opQueue = _opQueue.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<File> _resolveFile() async {
    final dir = await _directoryProvider();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File('${dir.path}/$fileName');
  }

  Future<void> _ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loadFuture ??= _loadFromDisk();
  }

  Future<void> _loadFromDisk() async {
    if (kIsWeb) {
      _loaded = true;
      return;
    }
    try {
      final file = await _resolveFile();
      if (!await file.exists()) {
        _loaded = true;
        return;
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        _loaded = true;
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! List<dynamic>) {
        _loaded = true;
        return;
      }
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          try {
            final msg = StoredWidgetMessage.fromJson(item);
            _cache[msg.messageId] = msg;
          } catch (_) {
            // Skip malformed single entries without losing the rest.
          }
        }
      }
    } catch (_) {
      // Corrupt or unreadable cache starts clean rather than crashing startup.
    } finally {
      _loaded = true;
    }
  }

  Future<void> _flush() async {
    if (kIsWeb) return;
    final file = await _resolveFile();
    final tmpFile = File('${file.path}.tmp');
    final encoded = jsonEncode(
      _cache.values.map((m) => m.toJson()).toList(growable: false),
    );
    await tmpFile.writeAsString(encoded, flush: true);
    await tmpFile.rename(file.path);
  }

  @override
  Future<bool> contains(String messageId) async {
    await _ensureLoaded();
    return _cache.containsKey(messageId);
  }

  @override
  Future<void> save(StoredWidgetMessage message) {
    return _serialized(() async {
      await _ensureLoaded();
      _cache[message.messageId] = message;
      await _flush();
    });
  }

  @override
  Future<void> saveAll(Iterable<StoredWidgetMessage> messages) {
    final batch = messages.toList(growable: false);
    if (batch.isEmpty) return Future<void>.value();
    return _serialized(() async {
      await _ensureLoaded();
      for (final message in batch) {
        _cache[message.messageId] = message;
      }
      await _flush();
    });
  }

  @override
  Future<List<StoredWidgetMessage>> listValid({DateTime? now}) async {
    await _ensureLoaded();
    final reference = (now ?? DateTime.now()).toUtc();
    final valid = _cache.values
        .where((m) => !m.isExpiredAt(reference))
        .toList(growable: false)
      ..sort((a, b) => b.payload.createdAt.compareTo(a.payload.createdAt));
    return valid;
  }

  @override
  Future<int> pruneExpired({DateTime? now}) {
    return _serialized(() async {
      await _ensureLoaded();
      final reference = (now ?? DateTime.now()).toUtc();
      final expiredKeys = _cache.entries
          .where((entry) => entry.value.isExpiredAt(reference))
          .map((entry) => entry.key)
          .toList(growable: false);
      if (expiredKeys.isEmpty) return 0;
      for (final key in expiredKeys) {
        _cache.remove(key);
      }
      await _flush();
      return expiredKeys.length;
    });
  }

  @override
  Future<void> clear() {
    return _serialized(() async {
      _cache.clear();
      _loaded = true;
      _loadFuture = null;
      if (kIsWeb) return;
      try {
        final file = await _resolveFile();
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {}
    });
  }
}
