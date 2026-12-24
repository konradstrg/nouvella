import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:nouvella/app/circles_controller.dart';
import 'package:nouvella/app/inbox_sync_controller.dart';
import 'package:nouvella/app/session_runtime.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/auth/auth_models.dart';
import 'package:nouvella/features/circles/circle_models.dart';
import 'package:nouvella/features/circles/circle_name_store.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/e2ee/peer_trust_store.dart';
import 'package:nouvella/features/supporter/supporter_billing_service.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/in_memory_backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';
import 'package:nouvella/features/widgets_sync/relay_sync_service.dart';
import 'package:nouvella/features/widgets_sync/supabase_backend_adapter.dart';

typedef BackendAdapterFactory = BackendAdapter Function(ServerConfig config);

/// Coordinator facade wiring workspace connection lifecycle, [CirclesController],
/// and [InboxSyncController] while exposing a clean reactive API for screens.
class AppController extends ChangeNotifier {
  AppController({
    ServerConfigStore? configStore,
    SecureStorage? secureStorage,
    KeyManager? keyManager,
    CipherService? cipherService,
    PeerTrustStore? peerTrustStore,
    CircleNameStore? circleNameStore,
    LocalWidgetStore? localWidgetStore,
    HomeWidgetBridge? homeWidgetBridge,
    SupporterBillingService? supporterBillingService,
    BackendAdapterFactory? backendFactory,
  })  : _configStore = configStore ?? SharedPrefsServerConfigStore(),
        _secureStorage = secureStorage ?? FlutterSecureStorageAdapter(),
        _cipherService = cipherService ?? X25519AesGcmCipherService(),
        _peerTrustStore = peerTrustStore ?? SharedPrefsPeerTrustStore(),
        _circleNameStore = circleNameStore ?? SharedPrefsCircleNameStore(),
        _localWidgetStore = localWidgetStore ??
            (kIsWeb ? InMemoryLocalWidgetStore() : FileLocalWidgetStore()),
        _homeWidgetBridge = homeWidgetBridge ?? const NativeHomeWidgetBridge(),
        supporterBillingService =
            supporterBillingService ?? MockSupporterBillingService() {
    _keyManager = keyManager ?? SecureKeyManager(storage: _secureStorage);
    _backendFactory = backendFactory ??
        (config) => SupabaseBackendAdapter(
              serverConfig: config,
              sessionStorage: _secureStorage,
            );
    circlesController = CirclesController(
      circleNameStore: _circleNameStore,
      peerTrustStore: _peerTrustStore,
    )..addListener(notifyListeners);

    inboxSyncController = InboxSyncController(
      localWidgetStore: _localWidgetStore,
      homeWidgetBridge: _homeWidgetBridge,
      onKeyChangeAlerts: circlesController.recordKeyChangeAlerts,
    )..addListener(notifyListeners);
  }

  final ServerConfigStore _configStore;
  final SecureStorage _secureStorage;
  late final KeyManager _keyManager;
  final CipherService _cipherService;
  final PeerTrustStore _peerTrustStore;
  final CircleNameStore _circleNameStore;
  final LocalWidgetStore _localWidgetStore;
  final HomeWidgetBridge _homeWidgetBridge;
  final SupporterBillingService supporterBillingService;
  late final BackendAdapterFactory _backendFactory;

  /// Focused sub-controller for circle state, invites, and TOFU key alerts.
  late final CirclesController circlesController;

  /// Focused sub-controller for local inbox messages, realtime, and widget sync.
  late final InboxSyncController inboxSyncController;

  SessionRuntime? _runtime;
  ServerConfig? _serverConfig;
  bool _initialized = false;
  bool _busy = false;
  bool _offlinePreview = false;
  String? _statusMessage;

  bool get isInitialized => _initialized;
  bool get isBusy => _busy;
  ServerConfig? get serverConfig => _serverConfig;
  bool get hasActiveWorkspace => _serverConfig != null || _offlinePreview;
  bool get isOfflinePreview => _offlinePreview;
  bool get isConnected =>
      !_offlinePreview &&
      _runtime != null &&
      _runtime?.authService.session != null;
  bool get isRealtimeActive => inboxSyncController.isRealtimeActive;
  String? get statusMessage => _statusMessage;
  AuthSession? get session => _runtime?.authService.session;
  DeviceRegistration? get device => _runtime?.authService.device;
  PublicKeyBundle? get publicKeyBundle => _runtime?.authService.publicKeyBundle;
  CipherService get cipherService => _cipherService;
  KeyManager get keyManager => _keyManager;
  List<Circle> get circles => circlesController.circles;
  String? get selectedCircleId => circlesController.selectedCircleId;
  Circle? get selectedCircle => circlesController.selectedCircle;
  List<StoredWidgetMessage> get inboxMessages =>
      inboxSyncController.inboxMessages;
  SyncReport? get lastSyncReport => inboxSyncController.lastSyncReport;
  List<PeerTrustEvaluation> get keyChangeAlerts =>
      circlesController.keyChangeAlerts;
  PeerTrustStore get peerTrustStore => _peerTrustStore;

  Future<void> initialize() async {
    _setBusy(true);
    try {
      await _homeWidgetBridge.initialize();
      await inboxSyncController.loadInitialLocalState();

      final savedConfig = await _configStore.load();
      if (savedConfig != null) {
        _serverConfig = savedConfig;
        await _wireBackend(
          _backendFactory(savedConfig),
          offline: false,
          newServerConfig: savedConfig,
        );
      } else {
        _statusMessage = 'Kein Supabase-Server konfiguriert.';
      }
    } catch (e) {
      _statusMessage = 'Verbindung fehlgeschlagen: $e';
    } finally {
      _initialized = true;
      _setBusy(false);
    }
  }

  /// Connects and initializes [candidateBackend] transactionally: if setup
  /// fails, the candidate is disposed and the currently active workspace stays
  /// intact.
  Future<void> _wireBackend(
    BackendAdapter candidateBackend, {
    required bool offline,
    ServerConfig? newServerConfig,
    bool persistConfig = false,
  }) async {
    final candidateRuntime = SessionRuntimeFactory.createForBackend(
      backend: candidateBackend,
      secureStorage: _secureStorage,
      keyManager: _keyManager,
      cipherService: _cipherService,
      peerTrustStore: _peerTrustStore,
      localWidgetStore: _localWidgetStore,
      homeWidgetBridge: _homeWidgetBridge,
    );

    List<Circle> loadedCircles;
    List<StoredWidgetMessage> loadedInbox;
    String localDeviceId;
    try {
      final identity = await candidateRuntime.authService.initializeDevice();
      localDeviceId = identity.device.id;
      loadedCircles = await circlesController.loadOrBootstrapCircles(
        candidateBackend,
        offline: offline,
      );
      loadedInbox = await candidateRuntime.syncService.loadValidLocalMessages();
    } catch (_) {
      await candidateRuntime.dispose();
      rethrow;
    }

    if (persistConfig && newServerConfig != null) {
      await _configStore.save(newServerConfig);
    }

    final previousRuntime = _runtime;
    _runtime = candidateRuntime;
    _offlinePreview = offline;
    if (newServerConfig != null) {
      _serverConfig = newServerConfig;
    } else if (offline) {
      _serverConfig = null;
    }

    circlesController.setCircles(loadedCircles);
    await inboxSyncController.attachRuntime(
      backend: candidateBackend,
      syncService: candidateRuntime.syncService,
      localDeviceId: localDeviceId,
      initialInbox: loadedInbox,
      circleIds: loadedCircles.map((c) => c.id),
    );
    _statusMessage = offline
        ? 'Offline-Vorschau aktiv (keine Serververbindung).'
        : 'Verbunden mit ${candidateBackend.serverConfig.normalizedUrl}';

    if (previousRuntime != null &&
        !identical(previousRuntime.backend, candidateBackend)) {
      await previousRuntime.dispose();
    }
  }

  /// Explicit opt-in offline preview mode (never auto-triggered by a fake URL).
  Future<void> startOfflinePreview() async {
    _setBusy(true);
    try {
      await _wireBackend(InMemoryBackendAdapter(), offline: true);
    } catch (e) {
      _statusMessage = 'Offline-Vorschau konnte nicht gestartet werden: $e';
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  Future<BackendHealthResult> testServerConfig(ServerConfig config) async {
    final probe = SupabaseBackendAdapter(serverConfig: config);
    try {
      return await probe.testConnection(config);
    } finally {
      await probe.dispose();
    }
  }

  /// Validates, connects, and persists [config] transactionally.
  Future<void> saveCustomServerConfig(ServerConfig config) async {
    _setBusy(true);
    try {
      await _wireBackend(
        _backendFactory(config),
        offline: false,
        newServerConfig: config,
        persistConfig: true,
      );
    } catch (e) {
      _statusMessage = 'Verbindung fehlgeschlagen: $e';
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  /// Clears saved server config and returns to the setup screen (or reconnects
  /// to a build-time bundled default if one was provided via `--dart-define`).
  Future<void> disconnectServer() async {
    _setBusy(true);
    try {
      await inboxSyncController.detach();
      await _runtime?.dispose();
      _runtime = null;
      _offlinePreview = false;
      circlesController.reset();

      final fallbackConfig = await _configStore.clear();
      _serverConfig = fallbackConfig;
      if (fallbackConfig != null) {
        await _wireBackend(
          _backendFactory(fallbackConfig),
          offline: false,
          newServerConfig: fallbackConfig,
        );
      } else {
        _statusMessage = 'Verbindung getrennt.';
      }
    } finally {
      _setBusy(false);
    }
  }

  void selectCircle(String circleId) => circlesController.selectCircle(circleId);

  Future<bool> requestPinHomeWidget() =>
      inboxSyncController.requestPinHomeWidget();

  Future<Circle> createCircle(String name) async {
    final backend = _runtime?.backend;
    if (backend == null) {
      throw StateError('Kein Server verbunden.');
    }
    _setBusy(true);
    try {
      final created = await circlesController.createCircle(backend, name);
      await inboxSyncController.syncRealtimeSubscriptions(
        circlesController.circles.map((c) => c.id),
      );
      return created;
    } finally {
      _setBusy(false);
    }
  }

  Future<CircleInvite> createInviteForSelectedCircle({
    int ttlHours = 24,
    int maxUses = 5,
  }) async {
    final backend = _runtime?.backend;
    final circleId = selectedCircleId;
    if (backend == null || circleId == null) {
      throw StateError('Bitte zuerst einen Kreis auswählen.');
    }
    _setBusy(true);
    try {
      return await backend.createCircleInvite(
        circleId: circleId,
        ttlHours: ttlHours,
        maxUses: maxUses,
      );
    } finally {
      _setBusy(false);
    }
  }

  Future<String> joinCircleByInvite(String rawCode) async {
    final backend = _runtime?.backend;
    if (backend == null) {
      throw StateError('Kein Server verbunden.');
    }
    _setBusy(true);
    try {
      final joinedCircleId =
          await circlesController.joinCircleByInvite(backend, rawCode);
      await inboxSyncController.syncRealtimeSubscriptions(
        circlesController.circles.map((c) => c.id),
      );
      return joinedCircleId;
    } finally {
      _setBusy(false);
    }
  }

  Future<void> renameCircle(String circleId, String newName) =>
      circlesController.renameCircle(circleId, newName);

  Future<void> leaveCircle(String circleId) async {
    final backend = _runtime?.backend;
    if (backend == null) {
      throw StateError('Kein Server verbunden.');
    }
    _setBusy(true);
    try {
      await circlesController.leaveCircle(backend, circleId);
      await inboxSyncController.syncRealtimeSubscriptions(
        circlesController.circles.map((c) => c.id),
      );
    } finally {
      _setBusy(false);
    }
  }

  Future<void> deleteCircle(String circleId) async {
    final backend = _runtime?.backend;
    if (backend == null) {
      throw StateError('Kein Server verbunden.');
    }
    _setBusy(true);
    try {
      await circlesController.deleteCircle(backend, circleId);
      await inboxSyncController.syncRealtimeSubscriptions(
        circlesController.circles.map((c) => c.id),
      );
    } finally {
      _setBusy(false);
    }
  }

  Future<int> sendPayloadToSelectedCircle(DecryptedPayload payload) async {
    final circleId = selectedCircleId;
    final localDevice = device;
    final syncService = _runtime?.syncService;
    if (circleId == null || localDevice == null || syncService == null) {
      throw StateError('Bitte zuerst einen Kreis auswählen.');
    }

    _setBusy(true);
    try {
      final changed = <PeerTrustEvaluation>[];
      try {
        final count = await syncService.sendSketchToCircle(
          circleId: circleId,
          senderDeviceId: localDevice.id,
          payload: payload,
          outKeyChanges: changed,
        );
        await syncCircle(circleId);
        return count;
      } finally {
        if (changed.isNotEmpty) {
          circlesController.recordKeyChangeAlerts(changed);
        }
      }
    } finally {
      _setBusy(false);
    }
  }

  Future<SyncReport?> syncCircle(
    String circleId, {
    bool forceFullSync = false,
  }) =>
      inboxSyncController.syncCircle(circleId, forceFullSync: forceFullSync);

  Future<SyncReport?> syncSelectedCircle({bool forceFullSync = false}) async {
    final circleId = selectedCircleId;
    if (circleId == null) return null;
    return syncCircle(circleId, forceFullSync: forceFullSync);
  }

  /// Explicitly approves a peer device's new identity key after out-of-band
  /// fingerprint comparison, then performs a full resync across circles.
  Future<void> acceptPeerKeyChange(PublicKeyBundle bundle) async {
    await circlesController.acceptPeerKeyChange(bundle);
    inboxSyncController.resetSyncCursors();
    for (final circle in circlesController.circles) {
      await syncCircle(circle.id, forceFullSync: true);
    }
  }

  /// Rotates this device's X25519 prekey while preserving its Ed25519 identity
  /// key and republishes the newly signed key bundle.
  Future<PublicKeyBundle> rotateLocalPreKey() async {
    final auth = _runtime?.authService;
    if (auth == null) {
      throw StateError('Kein Server verbunden.');
    }
    _setBusy(true);
    try {
      return await auth.rotatePreKeyAndRepublish();
    } finally {
      _setBusy(false);
    }
  }

  Future<int> pruneExpiredMessages() =>
      inboxSyncController.pruneExpiredMessages();

  void _setBusy(bool value) {
    _busy = value;
    notifyListeners();
  }

  @override
  void dispose() {
    circlesController.removeListener(notifyListeners);
    inboxSyncController.removeListener(notifyListeners);
    circlesController.dispose();
    inboxSyncController.dispose();
    unawaited(_runtime?.dispose());
    super.dispose();
  }
}
