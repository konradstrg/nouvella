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
import 'package:nouvella/features/e2ee/circle_key_store.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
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
    CircleKeyStore? circleKeyStore,
    CipherService? cipherService,
    CircleNameStore? circleNameStore,
    LocalWidgetStore? localWidgetStore,
    HomeWidgetBridge? homeWidgetBridge,
    BackendAdapterFactory? backendFactory,
  })  : _configStore = configStore ?? SharedPrefsServerConfigStore(),
        _secureStorage = secureStorage ?? FlutterSecureStorageAdapter(),
        _cipherService = cipherService ?? AesGcmCipherService(),
        _circleNameStore = circleNameStore ?? SharedPrefsCircleNameStore(),
        _localWidgetStore = localWidgetStore ??
            (kIsWeb ? InMemoryLocalWidgetStore() : FileLocalWidgetStore()),
        _homeWidgetBridge = homeWidgetBridge ?? const NativeHomeWidgetBridge() {
    _circleKeyStore =
        circleKeyStore ?? SecureCircleKeyStore(storage: _secureStorage);
    _backendFactory = backendFactory ??
        (config) => SupabaseBackendAdapter(
              serverConfig: config,
              sessionStorage: _secureStorage,
            );
    circlesController = CirclesController(
      circleNameStore: _circleNameStore,
      circleKeyStore: _circleKeyStore,
    )..addListener(notifyListeners);

    inboxSyncController = InboxSyncController(
      localWidgetStore: _localWidgetStore,
      homeWidgetBridge: _homeWidgetBridge,
    )..addListener(notifyListeners);
  }

  final ServerConfigStore _configStore;
  final SecureStorage _secureStorage;
  late final CircleKeyStore _circleKeyStore;
  final CipherService _cipherService;
  final CircleNameStore _circleNameStore;
  final LocalWidgetStore _localWidgetStore;
  final HomeWidgetBridge _homeWidgetBridge;
  late final BackendAdapterFactory _backendFactory;

  /// Focused sub-controller for circle state, local names, keys, and invites.
  late final CirclesController circlesController;

  /// Focused sub-controller for local inbox messages, realtime, and widget sync.
  late final InboxSyncController inboxSyncController;

  SessionRuntime? _runtime;
  ServerConfig? _serverConfig;
  bool _initialized = false;
  bool _busy = false;
  String? _statusMessage;

  bool get isInitialized => _initialized;
  bool get isBusy => _busy;
  ServerConfig? get serverConfig => _serverConfig;
  bool get hasActiveWorkspace => _serverConfig != null;
  bool get isConnected => _runtime?.authService.session != null;
  bool get isRealtimeActive => inboxSyncController.isRealtimeActive;
  String? get statusMessage => _statusMessage;
  AuthSession? get session => _runtime?.authService.session;
  DeviceRegistration? get device => _runtime?.authService.device;
  List<Circle> get circles => circlesController.circles;
  String? get selectedCircleId => circlesController.selectedCircleId;
  Circle? get selectedCircle => circlesController.selectedCircle;
  List<StoredWidgetMessage> get inboxMessages =>
      inboxSyncController.inboxMessages;

  BackendAdapter _requireBackend() {
    final backend = _runtime?.backend;
    if (backend == null) {
      throw StateError('Kein Server verbunden.');
    }
    return backend;
  }

  Future<T> _runBusy<T>(Future<T> Function() action) async {
    _busy = true;
    notifyListeners();
    try {
      return await action();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> _syncSubscriptions() =>
      inboxSyncController.syncRealtimeSubscriptions(
        circlesController.circles.map((c) => c.id),
      );

  Future<void> initialize() async {
    await _runBusy(() async {
      try {
        await _homeWidgetBridge.initialize();
        await inboxSyncController.loadInitialLocalState();

        final savedConfig = await _configStore.load();
        if (savedConfig != null) {
          _serverConfig = savedConfig;
          await _connect(savedConfig);
        } else {
          _statusMessage = 'Kein Supabase-Server konfiguriert.';
        }
      } catch (e) {
        _statusMessage = 'Verbindung fehlgeschlagen: $e';
      } finally {
        _initialized = true;
      }
    });
  }

  /// Connects and initializes [config] transactionally: if setup fails, the
  /// candidate runtime is disposed and the currently active workspace stays
  /// intact.
  Future<void> _connect(
    ServerConfig config, {
    bool persistConfig = false,
  }) async {
    final candidateBackend = _backendFactory(config);
    final candidateRuntime = SessionRuntimeFactory.createForBackend(
      backend: candidateBackend,
      secureStorage: _secureStorage,
      circleKeyStore: _circleKeyStore,
      cipherService: _cipherService,
      localWidgetStore: _localWidgetStore,
      homeWidgetBridge: _homeWidgetBridge,
    );

    List<Circle> loadedCircles;
    List<StoredWidgetMessage> loadedInbox;
    try {
      await candidateRuntime.authService.initializeDevice();
      loadedCircles = await circlesController.loadOrBootstrapCircles(
        candidateBackend,
      );
      loadedInbox = await candidateRuntime.syncService.loadValidLocalMessages();
    } catch (_) {
      await candidateRuntime.dispose();
      rethrow;
    }

    if (persistConfig) {
      await _configStore.save(config);
    }

    final previousRuntime = _runtime;
    _runtime = candidateRuntime;
    _serverConfig = config;

    circlesController.setCircles(loadedCircles);
    final circleIds = loadedCircles.map((c) => c.id);
    await inboxSyncController.attachRuntime(
      backend: candidateBackend,
      syncService: candidateRuntime.syncService,
      initialInbox: loadedInbox,
      circleIds: circleIds,
    );
    await inboxSyncController.syncAllCircles(circleIds);
    _statusMessage = 'Verbunden';

    if (previousRuntime != null &&
        !identical(previousRuntime.backend, candidateBackend)) {
      await previousRuntime.dispose();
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
    await _runBusy(() async {
      try {
        await _connect(config, persistConfig: true);
      } catch (e) {
        _statusMessage = 'Verbindung fehlgeschlagen: $e';
        rethrow;
      }
    });
  }

  void selectCircle(String circleId) => circlesController.selectCircle(circleId);

  Future<bool> requestPinHomeWidget() =>
      inboxSyncController.requestPinHomeWidget();

  Future<Circle> createCircle(String name) => _runBusy(() async {
        final created =
            await circlesController.createCircle(_requireBackend(), name);
        await _syncSubscriptions();
        return created;
      });

  Future<CircleInvite> createInviteForSelectedCircle({
    int ttlHours = 24,
    int maxUses = 5,
  }) =>
      _runBusy(
        () => circlesController.createInviteForSelectedCircle(
          _requireBackend(),
          ttlHours: ttlHours,
          maxUses: maxUses,
        ),
      );

  Future<String> joinCircleByInvite(String rawToken) => _runBusy(() async {
        final joinedCircleId = await circlesController.joinCircleByInvite(
          _requireBackend(),
          rawToken,
        );
        await _syncSubscriptions();
        await syncCircle(joinedCircleId, forceFullSync: true);
        return joinedCircleId;
      });

  Future<void> renameCircle(String circleId, String newName) =>
      circlesController.renameCircle(circleId, newName);

  Future<void> leaveCircle(String circleId) => _runBusy(() async {
        await circlesController.leaveCircle(_requireBackend(), circleId);
        await _syncSubscriptions();
      });

  Future<void> deleteCircle(String circleId) => _runBusy(() async {
        await circlesController.deleteCircle(_requireBackend(), circleId);
        await _syncSubscriptions();
      });

  Future<EncryptedEnvelope> sendPayloadToSelectedCircle(
    DecryptedPayload payload,
  ) =>
      _runBusy(() async {
        final circleId = selectedCircleId;
        final localDevice = device;
        final syncService = _runtime?.syncService;
        if (circleId == null || localDevice == null || syncService == null) {
          throw StateError('Bitte zuerst einen Kreis auswählen.');
        }

        final envelope = await syncService.sendSketchToCircle(
          circleId: circleId,
          senderDeviceId: localDevice.id,
          payload: payload,
        );
        await syncCircle(circleId);
        return envelope;
      });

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

  Future<void> syncAllCircles({bool forceFullSync = false}) =>
      inboxSyncController.syncAllCircles(
        circlesController.circles.map((c) => c.id),
        forceFullSync: forceFullSync,
      );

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
