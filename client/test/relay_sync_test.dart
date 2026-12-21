import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/auth/auth_service.dart';
import 'package:nouvella/features/circles/circle_name_store.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/crypto_exceptions.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/e2ee/peer_trust_store.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/in_memory_backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';
import 'package:nouvella/features/widgets_sync/relay_sync_service.dart';

void main() {
  group('Realtime sync, blob offload & TOFU protection', () {
    test('encrypts, signs, receives realtime event, decrypts, and updates widget',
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
        peerTrustStore: InMemoryPeerTrustStore(),
        circleNameStore: InMemoryCircleNameStore(),
        localWidgetStore: InMemoryLocalWidgetStore(),
        homeWidgetBridge: widgetBridge,
        backendFactory: (_) => sharedBackend,
      );

      await controller.initialize();
      final circle = await controller.createCircle('Paar');

      expect(controller.isRealtimeActive, isTrue);

      // Simulate an incoming v2 signed envelope from a partner device
      final partnerKeyManager =
          SecureKeyManager(storage: InMemorySecureStorage());
      final partnerKeys = await partnerKeyManager.getOrCreateDeviceKeyPair();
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
        senderKeyPair: partnerKeys,
      );

      await sharedBackend.sendEncryptedEnvelope(incomingEnvelope);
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

    test('offloads large payloads to encrypted-blobs and decrypts seamlessly',
        () async {
      final backend = InMemoryBackendAdapter();
      final storage = InMemorySecureStorage();
      final keyManager = SecureKeyManager(storage: storage);
      final auth = AuthService(
        backend: backend,
        keyManager: keyManager,
        secureStorage: storage,
      );
      final identity = await auth.initializeDevice();
      final circle = await backend.createCircle(localName: 'Blob-Test');

      final syncService = RelaySyncService(
        backend: backend,
        keyManager: keyManager,
        cipherService: X25519AesGcmCipherService(),
        localStore: InMemoryLocalWidgetStore(),
        widgetBridge: NoopHomeWidgetBridge(),
        peerTrustStore: InMemoryPeerTrustStore(),
        blobOffloadThresholdBytes: 64, // force offload for test payload
      );

      final bigCaption = List<String>.filled(40, 'Skizze').join('-');
      final sent = await syncService.sendSketchToCircle(
        circleId: circle.id,
        senderDeviceId: identity.device.id,
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 7, 2),
          caption: bigCaption,
        ),
      );
      expect(sent, equals(1));

      final wireEnvelopes =
          await backend.fetchEncryptedEnvelopes(circleId: circle.id);
      expect(wireEnvelopes.first.storagePath, isNotNull);

      final report = await syncService.syncCircle(
        circleId: circle.id,
        localDeviceId: identity.device.id,
      );
      expect(report.decryptedCount, equals(1));

      final stored = await syncService.loadValidLocalMessages();
      expect(stored.first.payload.caption, equals(bigCaption));
    });

    test('blocks sending when a peer device identity key changed until approved',
        () async {
      final backend = InMemoryBackendAdapter();
      final aliceStorage = InMemorySecureStorage();
      final aliceKm = SecureKeyManager(storage: aliceStorage);
      final aliceAuth = AuthService(
        backend: backend,
        keyManager: aliceKm,
        secureStorage: aliceStorage,
      );
      final alice = await aliceAuth.initializeDevice();
      final circle = await backend.createCircle(localName: 'TOFU-Kreis');

      // Publish a peer device bundle for the same circle member user
      final bobKm1 = SecureKeyManager(storage: InMemorySecureStorage());
      final bobBundle1 = await bobKm1.exportPublicKeyBundle(
        userId: alice.session.userId,
        deviceId: 'bob-device-1',
      );
      await backend.publishKeyBundle(bobBundle1);

      final trustStore = InMemoryPeerTrustStore();
      final syncService = RelaySyncService(
        backend: backend,
        keyManager: aliceKm,
        cipherService: X25519AesGcmCipherService(),
        localStore: InMemoryLocalWidgetStore(),
        widgetBridge: NoopHomeWidgetBridge(),
        peerTrustStore: trustStore,
      );

      // First send pins Bob's identity key via TOFU
      await syncService.sendSketchToCircle(
        circleId: circle.id,
        senderDeviceId: alice.device.id,
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 7, 3),
          caption: 'Erste Nachricht',
        ),
      );

      // Bob's device suddenly publishes a DIFFERENT Ed25519 identity key
      final bobKm2 = SecureKeyManager(storage: InMemorySecureStorage());
      final bobBundle2 = await bobKm2.exportPublicKeyBundle(
        userId: alice.session.userId,
        deviceId: 'bob-device-1',
      );
      await backend.publishKeyBundle(bobBundle2);

      // Sending must fail with UntrustedPeerKeyException
      await expectLater(
        syncService.sendSketchToCircle(
          circleId: circle.id,
          senderDeviceId: alice.device.id,
          payload: DecryptedPayload(
            type: SketchPayloadType.textNote,
            createdAt: DateTime.utc(2026, 7, 4),
            caption: 'Darf nicht ungeprüft gesendet werden',
          ),
        ),
        throwsA(isA<UntrustedPeerKeyException>()),
      );

      // After explicit user approval, sending succeeds again
      await trustStore.acceptKeyChange(bobBundle2);
      final sentAfterApprove = await syncService.sendSketchToCircle(
        circleId: circle.id,
        senderDeviceId: alice.device.id,
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 7, 4),
          caption: 'Nach Verifikation ok',
        ),
      );
      expect(sentAfterApprove, equals(2));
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
