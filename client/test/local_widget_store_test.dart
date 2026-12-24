import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/features/circles/invite_code_helper.dart';
import 'package:nouvella/features/e2ee/circle_key_store.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/widgets_sync/in_memory_backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';

void main() {
  group('FileLocalWidgetStore persistence and TTL pruning', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('widgetsketch_store_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('persists messages across instances and prunes expired TTL items',
        () async {
      final now = DateTime.utc(2026, 6, 1, 12, 0);
      final storeA = FileLocalWidgetStore(directoryProvider: () async => tempDir);

      final validMsg = StoredWidgetMessage(
        messageId: 'msg-valid',
        circleId: 'circle-1',
        senderDeviceId: 'dev-1',
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: now,
          caption: 'Noch gültig',
        ),
        receivedAt: now,
        expiresAt: now.add(const Duration(days: 2)),
      );

      final expiredMsg = StoredWidgetMessage(
        messageId: 'msg-expired',
        circleId: 'circle-1',
        senderDeviceId: 'dev-1',
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: now.subtract(const Duration(days: 8)),
          caption: 'Abgelaufen',
        ),
        receivedAt: now.subtract(const Duration(days: 8)),
        expiresAt: now.subtract(const Duration(hours: 1)),
      );

      await storeA.save(validMsg);
      await storeA.save(expiredMsg);

      // Simulate app restart with a fresh store instance pointing at same dir
      final storeB = FileLocalWidgetStore(directoryProvider: () async => tempDir);
      final pruned = await storeB.pruneExpired(now: now);
      expect(pruned, equals(1));

      final remaining = await storeB.listValid(now: now);
      expect(remaining.length, equals(1));
      expect(remaining.first.messageId, equals('msg-valid'));
      expect(remaining.first.payload.caption, equals('Noch gültig'));
      expect(await storeB.contains('msg-valid'), isTrue);
      expect(await storeB.contains('msg-expired'), isFalse);
    });

    test('serializes concurrent save, saveAll, and pruneExpired without data loss',
        () async {
      final now = DateTime.utc(2026, 6, 1, 12, 0);
      final store = FileLocalWidgetStore(directoryProvider: () async => tempDir);

      final futures = <Future<void>>[
        for (var i = 0; i < 15; i++)
          store.save(
            StoredWidgetMessage(
              messageId: 'single-$i',
              circleId: 'circle-1',
              senderDeviceId: 'dev-1',
              payload: DecryptedPayload(
                type: SketchPayloadType.textNote,
                createdAt: now.add(Duration(seconds: i)),
                caption: 'Msg $i',
              ),
              receivedAt: now,
              expiresAt: now.add(const Duration(days: 2)),
            ),
          ),
        store.saveAll([
          for (var i = 0; i < 5; i++)
            StoredWidgetMessage(
              messageId: 'batch-$i',
              circleId: 'circle-1',
              senderDeviceId: 'dev-1',
              payload: DecryptedPayload(
                type: SketchPayloadType.textNote,
                createdAt: now.add(Duration(seconds: 100 + i)),
                caption: 'Batch $i',
              ),
              receivedAt: now,
              expiresAt: now.add(const Duration(days: 2)),
            ),
        ]),
        store.pruneExpired(now: now).then((_) {}),
      ];

      await Future.wait(futures);

      // Reload from disk with fresh store instance to confirm clean atomic persistence
      final reloaded =
          FileLocalWidgetStore(directoryProvider: () async => tempDir);
      final valid = await reloaded.listValid(now: now);
      expect(valid.length, equals(20));
      expect(await reloaded.contains('single-14'), isTrue);
      expect(await reloaded.contains('batch-4'), isTrue);
    });
  });

  group('InviteCodeHelper & invite roundtrip', () {
    test('generates grouped code and deterministic SHA-256 hex digest', () async {
      final code = InviteCodeHelper.generateCode();
      expect(code, matches(RegExp(r'^[2-9A-Z]{4}-[2-9A-Z]{4}-[2-9A-Z]{4}$')));

      final hashA = await InviteCodeHelper.hashCodeForServer(code);
      final hashB = await InviteCodeHelper.hashCodeForServer(
        code.toLowerCase().replaceAll('-', ' '),
      );

      expect(hashA, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(hashA, equals(hashB));
    });

    test('InMemoryBackendAdapter creates and redeems circle invite', () async {
      final backend = InMemoryBackendAdapter();
      await backend.signInAnonymously();
      final circle = await backend.createCircle(localName: 'Familie');

      final invite = await backend.createCircleInvite(circleId: circle.id);
      final joinedId = await backend.joinCircleByInvite(invite.code);
      expect(joinedId, equals(circle.id));
    });

    test('formats and parses CODE#<key> shareable invite token', () {
      final code = InviteCodeHelper.generateCode();
      final key = CircleKeyStore.generateRandomKey();
      final token = InviteCodeHelper.formatShareableToken(
        code: code,
        circleKeyBytes: key,
      );

      final parsed = InviteCodeHelper.parseShareableToken(token);
      expect(parsed.code, equals(code));
      expect(parsed.circleKeyBytes, equals(key));

      expect(
        () => InviteCodeHelper.parseShareableToken(code),
        throwsFormatException,
      );
    });
  });
}
