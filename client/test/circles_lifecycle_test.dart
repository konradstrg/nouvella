import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/circles/circle_name_store.dart';
import 'package:nouvella/features/e2ee/circle_key_store.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/in_memory_backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';

void main() {
  group('Circle lifecycle & invite key exchange', () {
    AppController createController({
      required InMemoryCircleNameStore nameStore,
      required InMemoryCircleKeyStore keyStore,
      required InMemoryBackendAdapter backend,
    }) {
      return AppController(
        configStore: InMemoryServerConfigStore(
          initialConfig: ServerConfig.custom(
            serverUrl: 'https://selfhosted.example.org',
            anonKey: 'sb_publishable_test_key_123456',
          ),
        ),
        secureStorage: InMemorySecureStorage(),
        circleKeyStore: keyStore,
        circleNameStore: nameStore,
        localWidgetStore: InMemoryLocalWidgetStore(),
        homeWidgetBridge: NoopHomeWidgetBridge(),
        backendFactory: (_) => backend,
      );
    }

    test('renames circle locally and persists across controller restarts',
        () async {
      final nameStore = InMemoryCircleNameStore();
      final keyStore = InMemoryCircleKeyStore();
      final backend = InMemoryBackendAdapter();

      final controllerA = createController(
        nameStore: nameStore,
        keyStore: keyStore,
        backend: backend,
      );
      await controllerA.initialize();
      final circle = await controllerA.createCircle('Alter Name');

      await controllerA.renameCircle(circle.id, 'WG Küche');
      expect(controllerA.selectedCircle?.localName, equals('WG Küche'));
      expect(await nameStore.getName(circle.id), equals('WG Küche'));
      controllerA.dispose();

      final controllerB = createController(
        nameStore: nameStore,
        keyStore: keyStore,
        backend: backend,
      );
      await controllerB.initialize();
      final reloaded =
          controllerB.circles.where((c) => c.id == circle.id).first;
      expect(reloaded.localName, equals('WG Küche'));
      controllerB.dispose();
    });

    test('deleteCircle and leaveCircle remove circle and clear local circle key',
        () async {
      final keyStore = InMemoryCircleKeyStore();
      final controller = createController(
        nameStore: InMemoryCircleNameStore(),
        keyStore: keyStore,
        backend: InMemoryBackendAdapter(),
      );
      await controller.initialize();
      final first = controller.circles.first;
      final second = await controller.createCircle('Freunde');

      expect(await keyStore.getKey(second.id), isNotNull);
      expect(controller.circles.length, equals(2));
      expect(controller.selectedCircleId, equals(second.id));

      await controller.deleteCircle(second.id);
      expect(await keyStore.getKey(second.id), isNull);
      expect(controller.circles.length, equals(1));
      expect(controller.selectedCircleId, equals(first.id));

      await controller.leaveCircle(first.id);
      expect(await keyStore.getKey(first.id), isNull);
      expect(controller.circles, isEmpty);
      expect(controller.selectedCircleId, isNull);
      expect(controller.isRealtimeActive, isFalse);

      controller.dispose();
    });

    test('invite token shares circle key out-of-band so joiner decrypts sketches',
        () async {
      final sharedBackend = InMemoryBackendAdapter();
      final aliceKeyStore = InMemoryCircleKeyStore();
      final bobKeyStore = InMemoryCircleKeyStore();

      final alice = createController(
        nameStore: InMemoryCircleNameStore(),
        keyStore: aliceKeyStore,
        backend: sharedBackend,
      );
      await alice.initialize();
      final circle = await alice.createCircle('Familie');

      // Alice sends a sketch and creates a shareable CODE#<key> invite token
      await alice.sendPayloadToSelectedCircle(
        DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 8, 1, 14, 0),
          caption: 'Hallo Familie!',
        ),
      );
      final invite = await alice.createInviteForSelectedCircle();
      expect(invite.shareableToken, contains('#'));

      // Bob joins with the token, automatically stores the circle key, and decrypts
      final bob = createController(
        nameStore: InMemoryCircleNameStore(),
        keyStore: bobKeyStore,
        backend: sharedBackend,
      );
      await bob.initialize();
      final joinedId = await bob.joinCircleByInvite(invite.shareText);

      expect(joinedId, equals(circle.id));
      expect(
        await bobKeyStore.getKey(circle.id),
        equals(await aliceKeyStore.getKey(circle.id)),
      );
      expect(bob.inboxMessages.length, equals(1));
      expect(bob.inboxMessages.first.payload.caption, equals('Hallo Familie!'));

      alice.dispose();
      bob.dispose();
    });
  });
}
