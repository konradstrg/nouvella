import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/auth/auth_models.dart';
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

      // Simulate an incoming v2 signed envelope from a registered partner device
      final partnerKeyManager =
          SecureKeyManager(storage: InMemorySecureStorage());
      final partnerKeys = await partnerKeyManager.getOrCreateDeviceKeyPair();
      final partnerBundle = await partnerKeyManager.exportPublicKeyBundle(
        userId: controller.session!.userId,
        deviceId: 'partner-device-1',
      );
      await sharedBackend.publishKeyBundle(partnerBundle);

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

    test('rejects sending to unsigned peer PublicKeyBundle (no null-sig bypass)',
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
      final circle = await backend.createCircle(localName: 'Strict-Sig-Kreis');

      // Compromised relay strips signed_prekey_sig from Bob's bundle
      final bobKm = SecureKeyManager(storage: InMemorySecureStorage());
      final bobSigned = await bobKm.exportPublicKeyBundle(
        userId: alice.session.userId,
        deviceId: 'bob-unsigned-device',
      );
      final bobUnsigned = PublicKeyBundle(
        userId: bobSigned.userId,
        deviceId: bobSigned.deviceId,
        identityPublicKeyBase64: bobSigned.identityPublicKeyBase64,
        signedPreKeyBase64: bobSigned.signedPreKeyBase64,
        signedPreKeySignatureBase64: null,
        keyVersion: bobSigned.keyVersion,
        updatedAt: bobSigned.updatedAt,
      );
      await backend.publishKeyBundle(bobUnsigned);

      final syncService = RelaySyncService(
        backend: backend,
        keyManager: aliceKm,
        cipherService: X25519AesGcmCipherService(),
        localStore: InMemoryLocalWidgetStore(),
        widgetBridge: NoopHomeWidgetBridge(),
        peerTrustStore: InMemoryPeerTrustStore(),
      );

      await expectLater(
        syncService.sendSketchToCircle(
          circleId: circle.id,
          senderDeviceId: alice.device.id,
          payload: DecryptedPayload(
            type: SketchPayloadType.textNote,
            createdAt: DateTime.utc(2026, 7, 5),
            caption: 'Darf nicht an unsigniertes Bundle gehen',
          ),
        ),
        throwsA(isA<SignatureVerificationException>()),
      );
    });

    test('syncCircle rejects envelopes from unknown or unsigned sender devices',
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
      final circle = await backend.createCircle(localName: 'Auth-Check-Kreis');

      final cipher = X25519AesGcmCipherService();

      // 1. Unknown attacker device (no key bundle published in circle)
      final attackerKm = SecureKeyManager(storage: InMemorySecureStorage());
      final attackerKeys = await attackerKm.getOrCreateDeviceKeyPair();
      final forgedEnvelope = await cipher.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 7, 6),
          caption: 'Gefälschte Nachricht',
        ),
        circleId: circle.id,
        senderDeviceId: 'unknown-attacker-device',
        recipientDeviceId: alice.device.id,
        recipientPublicKeyBase64: alice.bundle.signedPreKeyBase64,
        senderKeyPair: attackerKeys,
      );
      await backend.sendEncryptedEnvelope(forgedEnvelope);

      // 2. Peer device with unsigned key bundle
      final unsignedKm = SecureKeyManager(storage: InMemorySecureStorage());
      final unsignedKeys = await unsignedKm.getOrCreateDeviceKeyPair();
      final unsignedBundle = PublicKeyBundle(
        userId: alice.session.userId,
        deviceId: 'peer-unsigned-dev',
        identityPublicKeyBase64: unsignedKeys.identityPublicKeyBase64,
        signedPreKeyBase64: unsignedKeys.preKeyPublicBase64,
        signedPreKeySignatureBase64: null,
        keyVersion: 1,
        updatedAt: DateTime.utc(2026, 7, 6),
      );
      await backend.publishKeyBundle(unsignedBundle);

      final unsignedEnvelope = await cipher.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 7, 6, 1),
          caption: 'Unsigniertes Bundle',
        ),
        circleId: circle.id,
        senderDeviceId: 'peer-unsigned-dev',
        recipientDeviceId: alice.device.id,
        recipientPublicKeyBase64: alice.bundle.signedPreKeyBase64,
        senderKeyPair: unsignedKeys,
      );
      await backend.sendEncryptedEnvelope(unsignedEnvelope);

      final syncService = RelaySyncService(
        backend: backend,
        keyManager: aliceKm,
        cipherService: cipher,
        localStore: InMemoryLocalWidgetStore(),
        widgetBridge: NoopHomeWidgetBridge(),
        peerTrustStore: InMemoryPeerTrustStore(),
      );

      final report = await syncService.syncCircle(
        circleId: circle.id,
        localDeviceId: alice.device.id,
      );
      expect(report.fetchedEnvelopes, equals(2));
      expect(report.decryptedCount, equals(0));
      expect(report.skippedCount, equals(2));
      expect(await syncService.loadValidLocalMessages(), isEmpty);
    });

    test('syncCircle rejects blobPointer with mismatched storagePath',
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
      final aliceKeys = await aliceKm.loadDeviceKeyPair();
      final circle = await backend.createCircle(localName: 'Blob-Path-Kreis');

      final cipher = X25519AesGcmCipherService();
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

      // Outer signed envelope claims a DIFFERENT storagePath than inner blobReference
      final mismatchedEnvelope = await cipher.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.blobPointer,
          createdAt: DateTime.utc(2026, 7, 7),
          blobReference: encBlob.reference,
        ),
        circleId: circle.id,
        senderDeviceId: alice.device.id,
        recipientDeviceId: alice.device.id,
        recipientPublicKeyBase64: alice.bundle.signedPreKeyBase64,
        senderKeyPair: aliceKeys,
        storagePath: '${circle.id}/11111111-1111-1111-1111-111111111111.bin',
      );
      await backend.sendEncryptedEnvelope(mismatchedEnvelope);

      final syncService = RelaySyncService(
        backend: backend,
        keyManager: aliceKm,
        cipherService: cipher,
        localStore: InMemoryLocalWidgetStore(),
        widgetBridge: NoopHomeWidgetBridge(),
        peerTrustStore: InMemoryPeerTrustStore(),
      );

      final report = await syncService.syncCircle(
        circleId: circle.id,
        localDeviceId: alice.device.id,
      );
      expect(report.decryptedCount, equals(0));
      expect(report.skippedCount, equals(1));
    });

    test('incremental sync skips already decrypted blobs and avoids redundant widget updates',
        () async {
      final backend = _CountingBlobBackend();
      final storage = InMemorySecureStorage();
      final keyManager = SecureKeyManager(storage: storage);
      final auth = AuthService(
        backend: backend,
        keyManager: keyManager,
        secureStorage: storage,
      );
      final identity = await auth.initializeDevice();
      final circle = await backend.createCircle(localName: 'Dedup-Kreis');
      final widgetBridge = NoopHomeWidgetBridge();

      final syncService = RelaySyncService(
        backend: backend,
        keyManager: keyManager,
        cipherService: X25519AesGcmCipherService(),
        localStore: InMemoryLocalWidgetStore(),
        widgetBridge: widgetBridge,
        peerTrustStore: InMemoryPeerTrustStore(),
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

      final first = await syncService.syncCircle(
        circleId: circle.id,
        localDeviceId: identity.device.id,
      );
      expect(first.decryptedCount, equals(1));
      expect(first.widgetUpdated, isTrue);
      expect(backend.blobDownloadCalls, equals(1));
      expect(widgetBridge.updateCount, equals(1));

      // Second sync must NOT re-download blob or re-publish unchanged widget
      final second = await syncService.syncCircle(
        circleId: circle.id,
        localDeviceId: identity.device.id,
      );
      expect(second.decryptedCount, equals(0));
      expect(second.alreadySyncedCount, equals(1));
      expect(second.widgetUpdated, isFalse);
      expect(backend.blobDownloadCalls, equals(1));
      expect(widgetBridge.updateCount, equals(1));

      // Concurrent sync bursts also coalesce cleanly without duplicate downloads
      await Future.wait([
        for (var i = 0; i < 4; i++)
          syncService.syncCircle(
            circleId: circle.id,
            localDeviceId: identity.device.id,
          ),
      ]);
      expect(backend.blobDownloadCalls, equals(1));
    });

    test('multi-circle realtime syncs incoming messages in non-selected circles',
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
      final circleA = await controller.createCircle('Kreis A');
      final circleB = await controller.createCircle('Kreis B');

      // Select Circle A while message arrives in Circle B
      controller.selectCircle(circleA.id);
      expect(controller.selectedCircleId, equals(circleA.id));

      final partnerKm = SecureKeyManager(storage: InMemorySecureStorage());
      final partnerKeys = await partnerKm.getOrCreateDeviceKeyPair();
      final partnerBundle = await partnerKm.exportPublicKeyBundle(
        userId: controller.session!.userId,
        deviceId: 'partner-dev-b',
      );
      await sharedBackend.publishKeyBundle(partnerBundle);

      final cipher = X25519AesGcmCipherService();
      final envForB = await cipher.encryptEnvelope(
        payload: DecryptedPayload(
          type: SketchPayloadType.textNote,
          createdAt: DateTime.utc(2026, 7, 9, 12, 0),
          caption: 'Nachricht in nicht ausgewähltem Kreis B',
        ),
        circleId: circleB.id,
        senderDeviceId: 'partner-dev-b',
        recipientDeviceId: controller.device!.id,
        recipientPublicKeyBase64: controller.publicKeyBundle!.signedPreKeyBase64,
        senderKeyPair: partnerKeys,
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
        peerTrustStore: InMemoryPeerTrustStore(),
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

      // Failing initial connection must NOT persist config or activate workspace
      await expectLater(
        controller.saveCustomServerConfig(badConfig),
        throwsStateError,
      );
      expect(await configStore.load(), isNull);
      expect(controller.hasActiveWorkspace, isFalse);
      expect(failingProbe?.disposed, isTrue);

      // Connecting to valid server succeeds and persists
      await controller.saveCustomServerConfig(goodConfig);
      expect(await configStore.load(), equals(goodConfig));
      expect(controller.isConnected, isTrue);
      expect(controller.serverConfig, equals(goodConfig));

      // Failing switch to broken server keeps previous working server active
      await expectLater(
        controller.saveCustomServerConfig(badConfig),
        throwsStateError,
      );
      expect(await configStore.load(), equals(goodConfig));
      expect(controller.isConnected, isTrue);
      expect(controller.serverConfig, equals(goodConfig));

      controller.dispose();
    });
  });
}
