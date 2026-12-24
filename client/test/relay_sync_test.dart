import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/auth/auth_models.dart';
import 'package:nouvella/features/auth/auth_service.dart';
import 'package:nouvella/features/circles/circle_name_store.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/circle_key_store.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/in_memory_backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';
import 'package:nouvella/features/widgets_sync/relay_sync_service.dart';

class _CountingBlobBackend extends InMemoryBackendAdapter {
  int blobDownloadCalls = 0;

  @override
  Future<Uint8List> downloadEncryptedBlob(String storagePath) {
    blobDownloadCalls++;
    return super.downloadEncryptedBlob(storagePath);
  }
}

class _FailingSignInBackend extends InMemoryBackendAdapter {
  _FailingSignInBackend({super.serverConfig});
  bool disposed = false;

  @override
  Future<AuthSession> signInAnonymously({String? pseudonym}) async {
    throw StateError('Simulated connection failure');
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await super.dispose();
  }
}

void main() {
  group('Circle-key realtime sync, blob offload & reliability', () {
    test('encrypts with circle key, receives realtime event, decrypts, and updates widget',
        () async {
      final sharedBackend = InMemoryBackendAdapter();
      final widgetBridge = NoopHomeWidgetBridge();
      final keyStore = InMemoryCircleKeyStore();
      final config = ServerConfig.custom(
        serverUrl: 'https://selfhosted.example.org',
        anonKey: 'sb_publishable_test_key_123456',
      );

      final controller = AppController(
        configStore: InMemoryServerConfigStore(initialConfig: config),
        secureStorage: InMemorySecureStorage(),
        circleKeyStore: keyStore,
        circleNameStore: InMemoryCircleNameStore(),
        localWidgetStore: InMemoryLocalWidgetStore(),
        homeWidgetBridge: widgetBridge,
        backendFactory: (_) => sharedBackend,
      );

      await controller.initialize();
      final circle = await controller.createCircle('Paar');
      final circleKey = (await keyStore.getKey(circle.id))!;

      expect(controller.isRealtimeActive, isTrue);

      final cipher = AesGcmCipherService();
      final incomingEnvelope = await cipher.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 7, 1, 10, 0),
          caption: 'Realtime-Hallo ans Widget!',
        ),
        circleId: circle.id,
        senderDeviceId: 'partner-device-1',
        circleKeyBytes: circleKey,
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
      final keyStore = InMemoryCircleKeyStore();
      final auth = AuthService(backend: backend, secureStorage: storage);
      final identity = await auth.initializeDevice();
      final circle = await backend.createCircle(localName: 'Blob-Test');
      await keyStore.generateAndSaveKey(circle.id);

      final syncService = RelaySyncService(
        backend: backend,
        circleKeyStore: keyStore,
        cipherService: AesGcmCipherService(),
        localStore: InMemoryLocalWidgetStore(),
        widgetBridge: NoopHomeWidgetBridge(),
        blobOffloadThresholdBytes: 64,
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
      expect(sent.storagePath, isNotNull);

      final report = await syncService.syncCircle(circleId: circle.id);
      expect(report.decryptedCount, equals(1));

      final stored = await syncService.loadValidLocalMessages();
      expect(stored.first.payload.caption, equals(bigCaption));
    });

    test('syncCircle skips envelopes cleanly when local circle key is missing',
        () async {
      final backend = InMemoryBackendAdapter();
      final storage = InMemorySecureStorage();
      final auth = AuthService(backend: backend, secureStorage: storage);
      final identity = await auth.initializeDevice();
      final circle = await backend.createCircle(localName: 'Ohne-Key');

      final cipher = AesGcmCipherService();
      final otherKey = CircleKeyStore.generateRandomKey();
      final envelope = await cipher.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 7, 6),
          caption: 'Unlesbar ohne Key',
        ),
        circleId: circle.id,
        senderDeviceId: identity.device.id,
        circleKeyBytes: otherKey,
      );
      await backend.sendEncryptedEnvelope(envelope);

      final syncService = RelaySyncService(
        backend: backend,
        circleKeyStore: InMemoryCircleKeyStore(),
        cipherService: cipher,
        localStore: InMemoryLocalWidgetStore(),
        widgetBridge: NoopHomeWidgetBridge(),
      );

      final report = await syncService.syncCircle(circleId: circle.id);
      expect(report.decryptedCount, equals(0));
      expect(report.skippedCount, equals(1));
    });

    test('syncCircle rejects blobPointer with mismatched storagePath',
        () async {
      final backend = InMemoryBackendAdapter();
      final storage = InMemorySecureStorage();
      final keyStore = InMemoryCircleKeyStore();
      final auth = AuthService(backend: backend, secureStorage: storage);
      final identity = await auth.initializeDevice();
      final circle = await backend.createCircle(localName: 'Blob-Path-Kreis');
      final circleKey = await keyStore.generateAndSaveKey(circle.id);

      final cipher = AesGcmCipherService();
      final innerPayload = DecryptedPayload(
        type: SketchPayloadType.textNote,
        createdAt: DateTime.utc(2026, 7, 7),
        caption: 'Innerer Blob',
      );
      final otherPath = '${circle.id}/22222222-2222-2222-2222-222222222222.bin';
      final encBlob = await cipher.encryptBlob(
        plaintextBytes: innerPayload.toUtf8Bytes(),
        circleId: circle.id,
        storagePath: otherPath,
      );
      await backend.uploadEncryptedBlob(
        circleId: circle.id,
        messageId: '22222222-2222-2222-2222-222222222222',
        encryptedBytes: encBlob.ciphertextBytes,
      );

      final mismatchedEnvelope = await cipher.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.blobPointer,
          createdAt: DateTime.utc(2026, 7, 7),
          blobReference: encBlob.reference,
        ),
        circleId: circle.id,
        senderDeviceId: identity.device.id,
        circleKeyBytes: circleKey,
        storagePath: '${circle.id}/11111111-1111-1111-1111-111111111111.bin',
      );
      await backend.sendEncryptedEnvelope(mismatchedEnvelope);

      final syncService = RelaySyncService(
        backend: backend,
        circleKeyStore: keyStore,
        cipherService: cipher,
        localStore: InMemoryLocalWidgetStore(),
        widgetBridge: NoopHomeWidgetBridge(),
      );

      final report = await syncService.syncCircle(circleId: circle.id);
      expect(report.decryptedCount, equals(0));
      expect(report.skippedCount, equals(1));
    });

    test('incremental sync skips already decrypted blobs and coalesces concurrent bursts',
        () async {
      final backend = _CountingBlobBackend();
      final storage = InMemorySecureStorage();
      final keyStore = InMemoryCircleKeyStore();
      final auth = AuthService(backend: backend, secureStorage: storage);
      final identity = await auth.initializeDevice();
      final circle = await backend.createCircle(localName: 'Dedup-Kreis');
      await keyStore.generateAndSaveKey(circle.id);
      final widgetBridge = NoopHomeWidgetBridge();

      final syncService = RelaySyncService(
        backend: backend,
        circleKeyStore: keyStore,
        cipherService: AesGcmCipherService(),
        localStore: InMemoryLocalWidgetStore(),
        widgetBridge: widgetBridge,
        blobOffloadThresholdBytes: 64,
      );

      final bigCaption = List<String>.filled(30, 'Dedup').join('-');
      await syncService.sendSketchToCircle(
        circleId: circle.id,
        senderDeviceId: identity.device.id,
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 7, 8),
          caption: bigCaption,
        ),
      );

      final first = await syncService.syncCircle(circleId: circle.id);
      expect(first.decryptedCount, equals(1));
      expect(first.widgetUpdated, isTrue);
      expect(backend.blobDownloadCalls, equals(1));
      expect(widgetBridge.updateCount, equals(1));

      final second = await syncService.syncCircle(circleId: circle.id);
      expect(second.decryptedCount, equals(0));
      expect(second.alreadySyncedCount, equals(1));
      expect(second.widgetUpdated, isFalse);
      expect(backend.blobDownloadCalls, equals(1));
      expect(widgetBridge.updateCount, equals(1));

      await Future.wait([
        for (var i = 0; i < 4; i++) syncService.syncCircle(circleId: circle.id),
      ]);
      expect(backend.blobDownloadCalls, equals(1));
    });

    test('multi-circle realtime syncs incoming messages in non-selected circles',
        () async {
      final sharedBackend = InMemoryBackendAdapter();
      final widgetBridge = NoopHomeWidgetBridge();
      final keyStore = InMemoryCircleKeyStore();
      final config = ServerConfig.custom(
        serverUrl: 'https://selfhosted.example.org',
        anonKey: 'sb_publishable_test_key_123456',
      );

      final controller = AppController(
        configStore: InMemoryServerConfigStore(initialConfig: config),
        secureStorage: InMemorySecureStorage(),
        circleKeyStore: keyStore,
        circleNameStore: InMemoryCircleNameStore(),
        localWidgetStore: InMemoryLocalWidgetStore(),
        homeWidgetBridge: widgetBridge,
        backendFactory: (_) => sharedBackend,
      );

      await controller.initialize();
      final circleA = await controller.createCircle('Kreis A');
      final circleB = await controller.createCircle('Kreis B');
      final keyB = (await keyStore.getKey(circleB.id))!;

      controller.selectCircle(circleA.id);
      expect(controller.selectedCircleId, equals(circleA.id));

      final cipher = AesGcmCipherService();
      final envForB = await cipher.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 7, 9, 12, 0),
          caption: 'Nachricht in nicht ausgewähltem Kreis B',
        ),
        circleId: circleB.id,
        senderDeviceId: 'partner-dev-b',
        circleKeyBytes: keyB,
      );

      await sharedBackend.sendEncryptedEnvelope(envForB);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(controller.inboxMessages.length, equals(1));
      expect(controller.inboxMessages.first.circleId, equals(circleB.id));
      expect(
        widgetBridge.lastPublished?.caption,
        equals('Nachricht in nicht ausgewähltem Kreis B'),
      );

      controller.dispose();
    });

    test('saveCustomServerConfig does not persist config or break active workspace on failure',
        () async {
      final configStore = InMemoryServerConfigStore();
      final goodConfig = ServerConfig.custom(
        serverUrl: 'https://good.example.org',
        anonKey: 'sb_publishable_good_key_123456',
      );
      final badConfig = ServerConfig.custom(
        serverUrl: 'https://broken.example.org',
        anonKey: 'sb_publishable_bad_key_1234567',
      );

      _FailingSignInBackend? failingProbe;
      final controller = AppController(
        configStore: configStore,
        secureStorage: InMemorySecureStorage(),
        circleKeyStore: InMemoryCircleKeyStore(),
        circleNameStore: InMemoryCircleNameStore(),
        localWidgetStore: InMemoryLocalWidgetStore(),
        homeWidgetBridge: NoopHomeWidgetBridge(),
        backendFactory: (cfg) {
          if (cfg.normalizedUrl == badConfig.normalizedUrl) {
            return failingProbe = _FailingSignInBackend(serverConfig: cfg);
          }
          return InMemoryBackendAdapter(serverConfig: cfg);
        },
      );

      await controller.initialize();
      expect(controller.hasActiveWorkspace, isFalse);

      await expectLater(
        controller.saveCustomServerConfig(badConfig),
        throwsStateError,
      );
      expect(await configStore.load(), isNull);
      expect(controller.hasActiveWorkspace, isFalse);
      expect(failingProbe?.disposed, isTrue);

      await controller.saveCustomServerConfig(goodConfig);
      expect(await configStore.load(), equals(goodConfig));
      expect(controller.isConnected, isTrue);
      expect(controller.serverConfig, equals(goodConfig));

      await expectLater(
        controller.saveCustomServerConfig(badConfig),
        throwsStateError,
      );
      expect(await configStore.load(), equals(goodConfig));
      expect(controller.isConnected, isTrue);
      expect(controller.serverConfig, equals(goodConfig));

      controller.dispose();
    });

    test('AuthService scopes deviceId per Supabase userId to prevent RLS upsert collisions',
        () async {
      final sharedStorage = InMemorySecureStorage();

      final backendUserA = InMemoryBackendAdapter();
      final authA = AuthService(
        backend: backendUserA,
        secureStorage: sharedStorage,
      );
      final idA1 = await authA.initializeDevice();
      final idA2 = await authA.initializeDevice();
      expect(idA2.device.id, equals(idA1.device.id));

      final backendUserB = InMemoryBackendAdapter();
      final authB = AuthService(
        backend: backendUserB,
        secureStorage: sharedStorage,
      );
      final idB = await authB.initializeDevice();
      expect(idB.session.userId, isNot(equals(idA1.session.userId)));
      expect(idB.device.id, isNot(equals(idA1.device.id)));
    });

    test('initialize automatically syncs pending circle sketches and updates widget',
        () async {
      final sharedBackend = InMemoryBackendAdapter();
      await sharedBackend.signInAnonymously();
      final circle = await sharedBackend.createCircle(localName: 'AutoSync');

      final keyStore = InMemoryCircleKeyStore();
      final circleKey = await keyStore.generateAndSaveKey(circle.id);

      // Enqueue a sketch while the recipient app is closed
      final cipher = AesGcmCipherService();
      final pending = await cipher.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 9, 1, 8, 30),
          caption: 'Guten Morgen beim Öffnen!',
        ),
        circleId: circle.id,
        senderDeviceId: 'sender-dev',
        circleKeyBytes: circleKey,
      );
      await sharedBackend.sendEncryptedEnvelope(pending);

      final widgetBridge = NoopHomeWidgetBridge();
      final controller = AppController(
        configStore: InMemoryServerConfigStore(
          initialConfig: ServerConfig.custom(
            serverUrl: 'https://selfhosted.example.org',
            anonKey: 'sb_publishable_test_key_123456',
          ),
        ),
        secureStorage: InMemorySecureStorage(),
        circleKeyStore: keyStore,
        circleNameStore: InMemoryCircleNameStore(),
        localWidgetStore: InMemoryLocalWidgetStore(),
        homeWidgetBridge: widgetBridge,
        backendFactory: (_) => sharedBackend,
      );

      await controller.initialize();

      expect(controller.inboxMessages.length, equals(1));
      expect(
        controller.inboxMessages.first.payload.caption,
        equals('Guten Morgen beim Öffnen!'),
      );
      expect(
        widgetBridge.lastPublished?.caption,
        equals('Guten Morgen beim Öffnen!'),
      );

      controller.dispose();
    });
  });
}
