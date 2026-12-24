import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/circles/circle_name_store.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/e2ee/peer_trust_store.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/in_memory_backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';

void main() {
  group('Circle lifecycle & peer key verification', () {
    AppController createController({
      required InMemoryCircleNameStore nameStore,
      required InMemoryPeerTrustStore trustStore,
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
        peerTrustStore: trustStore,
        circleNameStore: nameStore,
        localWidgetStore: InMemoryLocalWidgetStore(),
        homeWidgetBridge: NoopHomeWidgetBridge(),
        backendFactory: (_) => backend,
      );
    }

    test('renames circle locally and persists across controller restarts',
        () async {
      final nameStore = InMemoryCircleNameStore();
      final trustStore = InMemoryPeerTrustStore();
      final backend = InMemoryBackendAdapter();

      final controllerA = createController(
        nameStore: nameStore,
        trustStore: trustStore,
        backend: backend,
      );
      await controllerA.initialize();
      final circle = await controllerA.createCircle('Alter Name');

      await controllerA.renameCircle(circle.id, 'WG Küche');
      expect(controllerA.selectedCircle?.localName, equals('WG Küche'));
      expect(await nameStore.getName(circle.id), equals('WG Küche'));
      controllerA.dispose();

      // Fresh controller re-attaching to same backend + CircleNameStore keeps local name
      final controllerB = createController(
        nameStore: nameStore,
        trustStore: trustStore,
        backend: backend,
      );
      await controllerB.initialize();
      final reloaded =
          controllerB.circles.where((c) => c.id == circle.id).first;
      expect(reloaded.localName, equals('WG Küche'));
      controllerB.dispose();
    });

    test('deleteCircle and leaveCircle update list and active selection',
        () async {
      final controller = createController(
        nameStore: InMemoryCircleNameStore(),
        trustStore: InMemoryPeerTrustStore(),
        backend: InMemoryBackendAdapter(),
      );
      await controller.initialize();
      final first = controller.circles.first;
      final second = await controller.createCircle('Freunde');

      expect(controller.circles.length, equals(2));
      expect(controller.selectedCircleId, equals(second.id));

      await controller.deleteCircle(second.id);
      expect(controller.circles.length, equals(1));
      expect(controller.selectedCircleId, equals(first.id));

      await controller.leaveCircle(first.id);
      expect(controller.circles, isEmpty);
      expect(controller.selectedCircleId, isNull);
      expect(controller.isRealtimeActive, isFalse);

      controller.dispose();
    });

    test('acceptPeerKeyChange marks the newly accepted key as verified',
        () async {
      final trustStore = InMemoryPeerTrustStore();
      final controller = createController(
        nameStore: InMemoryCircleNameStore(),
        trustStore: trustStore,
        backend: InMemoryBackendAdapter(),
      );
      await controller.initialize();

      final peerKm = SecureKeyManager(storage: InMemorySecureStorage());
      final peerBundle = await peerKm.exportPublicKeyBundle(
        userId: 'user-peer',
        deviceId: 'device-peer-1',
      );

      await controller.acceptPeerKeyChange(peerBundle);
      final record = await trustStore.getRecord('device-peer-1');
      expect(record, isNotNull);
      expect(record!.verified, isTrue);
      expect(record.lastVerifiedAt, isNotNull);

      final eval = await trustStore.evaluateAndPin(peerBundle);
      expect(eval.status, equals(PeerTrustStatus.verified));

      controller.dispose();
    });
  });
}
