import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/auth/auth_service.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/in_memory_backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';

void main() {
  group('Realtime sync & HomeWidgetBridge pipeline', () {
    test('encrypts, sends, receives realtime notification, decrypts, and updates widget',
        () async {
      final sharedBackend = InMemoryBackendAdapter();
      final widgetBridge = NoopHomeWidgetBridge();
      final config = ServerConfig.custom(
        serverUrl: 'https://selfhosted.example.org',
        anonKey: 'sb_publishable_test_key_123456',
      );

      final controller = AppController(
        configStore: InMemoryServerConfigStore(initialConfig: config),
        secureStorage: InMemorySecureStorage(),
        localWidgetStore: InMemoryLocalWidgetStore(),
        homeWidgetBridge: widgetBridge,
        backendFactory: (_) => sharedBackend,
      );

      await controller.initialize();
      final circle = await controller.createCircle('Paar');

      expect(controller.isRealtimeActive, isTrue);

      // Simulate an incoming encrypted envelope sent by another device in the same circle
      final localBundle = controller.publicKeyBundle!;
      final cipher = X25519AesGcmCipherService();
      final incomingEnvelope = await cipher.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 7, 1, 10, 0),
          caption: 'Realtime-Hallo ans Widget!',
        ),
        circleId: circle.id,
        senderDeviceId: 'partner-device-1',
        recipientDeviceId: controller.device!.id,
        recipientPublicKeyBase64: localBundle.signedPreKeyBase64,
      );

      await sharedBackend.sendEncryptedEnvelope(incomingEnvelope);
      // Allow async stream listener + syncCircle to finish
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.inboxMessages.length, equals(1));
      expect(
        controller.inboxMessages.first.payload.caption,
        equals('Realtime-Hallo ans Widget!'),
      );
      expect(widgetBridge.updateCount, greaterThanOrEqualTo(1));
      expect(
        widgetBridge.lastPublished?.caption,
        equals('Realtime-Hallo ans Widget!'),
      );

      final pinRequested = await controller.requestPinHomeWidget();
      expect(pinRequested, isTrue);
      expect(widgetBridge.pinRequestCount, equals(1));

      controller.dispose();
    });

    test('AuthService scopes deviceId per Supabase userId to prevent RLS upsert collisions',
        () async {
      final sharedStorage = InMemorySecureStorage();
      final km = SecureKeyManager(storage: sharedStorage);

      final backendUserA = InMemoryBackendAdapter();
      final authA = AuthService(
        backend: backendUserA,
        keyManager: km,
        secureStorage: sharedStorage,
      );
      final idA1 = await authA.initializeDevice();
      final idA2 = await authA.initializeDevice();
      expect(idA2.device.id, equals(idA1.device.id));

      final backendUserB = InMemoryBackendAdapter();
      final authB = AuthService(
        backend: backendUserB,
        keyManager: km,
        secureStorage: sharedStorage,
      );
      final idB = await authB.initializeDevice();
      expect(idB.session.userId, isNot(equals(idA1.session.userId)));
      expect(idB.device.id, isNot(equals(idA1.device.id)));
    });
  });
}
