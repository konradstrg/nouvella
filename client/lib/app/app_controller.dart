import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/auth/auth_models.dart';
import 'package:nouvella/features/auth/auth_service.dart';
import 'package:nouvella/features/circles/circle_models.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/supporter/supporter_billing_service.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/in_memory_backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';
import 'package:nouvella/features/widgets_sync/relay_sync_service.dart';
import 'package:nouvella/features/widgets_sync/supabase_backend_adapter.dart';

typedef BackendAdapterFactory = BackendAdapter Function(ServerConfig config);

/// Central state controller coordinating self-hosted server configuration,
/// auth/device setup, circles & invites, E2EE send/sync, and local persistence.
class AppController extends ChangeNotifier {
  AppController({
    ServerConfigStore? configStore,
    SecureStorage? secureStorage,
    KeyManager? keyManager,
    CipherService? cipherService,
    LocalWidgetStore? localWidgetStore,
    HomeWidgetBridge? homeWidgetBridge,
    SupporterBillingService? supporterBillingService,
    BackendAdapterFactory? backendFactory,
  })  : _configStore = configStore ?? SharedPrefsServerConfigStore(),
        _secureStorage = secureStorage ?? FlutterSecureStorageAdapter(),
        _cipherService = cipherService ?? X25519AesGcmCipherService(),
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
  }

  final ServerConfigStore _configStore;
  final SecureStorage _secureStorage;
  late final KeyManager _keyManager;
  final CipherService _cipherService;
  final LocalWidgetStore _localWidgetStore;
  final HomeWidgetBridge _homeWidgetBridge;
  final SupporterBillingService supporterBillingService;
  late final BackendAdapterFactory _backendFactory;

  BackendAdapter? _backend;
  AuthService? _authService;
  RelaySyncService? _syncService;
  StreamSubscription<String>? _realtimeSubscription;
  bool _realtimeActive = false;

  ServerConfig? _serverConfig;
  bool _initialized = false;
  bool _busy = false;
  bool _offlinePreview = false;
  String? _statusMessage;
  List<Circle> _circles = const <Circle>[];
  String? _selectedCircleId;
  List<StoredWidgetMessage> _inboxMessages = const <StoredWidgetMessage>[];
  SyncReport? _lastSyncReport;

  bool get isInitialized => _initialized;
  bool get isBusy => _busy;
  ServerConfig? get serverConfig => _serverConfig;
  bool get hasActiveWorkspace => _serverConfig != null || _offlinePreview;
  bool get isOfflinePreview => _offlinePreview;
  bool get isConnected =>
      !_offlinePreview && _backend != null && _authService?.session != null;
  bool get isRealtimeActive => _realtimeActive;
  String? get statusMessage => _statusMessage;
  AuthSession? get session => _authService?.session;
  DeviceRegistration? get device => _authService?.device;
  PublicKeyBundle? get publicKeyBundle => _authService?.publicKeyBundle;
  CipherService get cipherService => _cipherService;
  KeyManager get keyManager => _keyManager;
  List<Circle> get circles => _circles;
  String? get selectedCircleId => _selectedCircleId;
  Circle? get selectedCircle =>
      _circles.where((c) => c.id == _selectedCircleId).firstOrNull;
  List<StoredWidgetMessage> get inboxMessages => _inboxMessages;
  SyncReport? get lastSyncReport => _lastSyncReport;

  Future<void> initialize() async {
    _setBusy(true);
    try {
      await _homeWidgetBridge.initialize();
      await _localWidgetStore.pruneExpired();
      _inboxMessages = await _localWidgetStore.listValid();

      _serverConfig = await _configStore.load();
      if (_serverConfig != null) {
        await _wireBackend(_backendFactory(_serverConfig!), offline: false);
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

  Future<void> _wireBackend(
    BackendAdapter backend, {
    required bool offline,
  }) async {
    await _backend?.dispose();

    final authService = AuthService(
      backend: backend,
      keyManager: _keyManager,
      secureStorage: _secureStorage,
    );
    final syncService = RelaySyncService(
      backend: backend,
      keyManager: _keyManager,
      cipherService: _cipherService,
      localStore: _localWidgetStore,
      widgetBridge: _homeWidgetBridge,
    );

    _backend = backend;
    _authService = authService;
    _syncService = syncService;
    _offlinePreview = offline;

    await authService.initializeDevice();
    _circles = await backend.listCircles();
    if (_circles.isEmpty) {
      final defaultCircle = await backend.createCircle(
        localName: offline ? 'Offline-Kreis' : 'Mein Kreis',
      );
      _circles = <Circle>[defaultCircle];
    }
    _selectedCircleId = _circles.isNotEmpty ? _circles.first.id : null;
    _inboxMessages = await syncService.loadValidLocalMessages();
    await _resubscribeRealtime();
    _statusMessage = offline
        ? 'Offline-Vorschau aktiv (keine Serververbindung).'
        : 'Verbunden mit ${backend.serverConfig.normalizedUrl}';
  }

  Future<void> _resubscribeRealtime() async {
    await _realtimeSubscription?.cancel();
    _realtimeSubscription = null;
    _realtimeActive = false;

    final backend = _backend;
    final circleId = _selectedCircleId;
    if (backend == null || circleId == null) {
      return;
    }

    _realtimeSubscription = backend.subscribeToCircleMessages(circleId).listen(
      (_) {
        unawaited(syncSelectedCircle());
      },
      onError: (_) {
        _realtimeActive = false;
        notifyListeners();
      },
    );
    _realtimeActive = true;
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

  Future<void> saveCustomServerConfig(ServerConfig config) async {
    _setBusy(true);
    try {
      await _configStore.save(config);
      _serverConfig = config;
      await _wireBackend(_backendFactory(config), offline: false);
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
      await _realtimeSubscription?.cancel();
      _realtimeSubscription = null;
      _realtimeActive = false;
      await _backend?.dispose();
      _backend = null;
      _authService = null;
      _syncService = null;
      _offlinePreview = false;
      _circles = const <Circle>[];
      _selectedCircleId = null;
      _lastSyncReport = null;

      _serverConfig = await _configStore.clear();
      if (_serverConfig != null) {
        await _wireBackend(_backendFactory(_serverConfig!), offline: false);
      } else {
        _statusMessage = 'Verbindung getrennt.';
      }
    } finally {
      _setBusy(false);
    }
  }

  void selectCircle(String circleId) {
    if (_selectedCircleId == circleId) return;
    _selectedCircleId = circleId;
    unawaited(_resubscribeRealtime());
    notifyListeners();
  }

  Future<bool> requestPinHomeWidget() => _homeWidgetBridge.requestPinWidget();

  Future<Circle> createCircle(String name) async {
    final backend = _backend;
    if (backend == null) {
      throw StateError('Kein Server verbunden.');
    }
    _setBusy(true);
    try {
      final created = await backend.createCircle(localName: name.trim());
      _circles = await backend.listCircles();
      _selectedCircleId = created.id;
      await _resubscribeRealtime();
      return created;
    } finally {
      _setBusy(false);
    }
  }

  Future<CircleInvite> createInviteForSelectedCircle({
    int ttlHours = 24,
    int maxUses = 5,
  }) async {
    final backend = _backend;
    final circleId = _selectedCircleId;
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
    final backend = _backend;
    if (backend == null) {
      throw StateError('Kein Server verbunden.');
    }
    _setBusy(true);
    try {
      final joinedCircleId = await backend.joinCircleByInvite(rawCode);
      _circles = await backend.listCircles();
      _selectedCircleId = joinedCircleId;
      await _resubscribeRealtime();
      return joinedCircleId;
    } finally {
      _setBusy(false);
    }
  }

  Future<int> sendPayloadToSelectedCircle(DecryptedPayload payload) async {
    final circleId = _selectedCircleId;
    final localDevice = device;
    final syncService = _syncService;
    if (circleId == null || localDevice == null || syncService == null) {
      throw StateError('Bitte zuerst einen Kreis auswählen.');
    }

    _setBusy(true);
    try {
      final count = await syncService.sendSketchToCircle(
        circleId: circleId,
        senderDeviceId: localDevice.id,
        payload: payload,
      );
      await syncSelectedCircle();
      return count;
    } finally {
      _setBusy(false);
    }
  }

  Future<SyncReport?> syncSelectedCircle() async {
    final circleId = _selectedCircleId;
    final localDevice = device;
    final syncService = _syncService;
    if (circleId == null || localDevice == null || syncService == null) {
      return null;
    }

    _lastSyncReport = await syncService.syncCircle(
      circleId: circleId,
      localDeviceId: localDevice.id,
    );
    _inboxMessages = await syncService.loadValidLocalMessages();
    notifyListeners();
    return _lastSyncReport;
  }

  Future<int> pruneExpiredMessages() async {
    final removed = await _localWidgetStore.pruneExpired();
    _inboxMessages = await _localWidgetStore.listValid();
    notifyListeners();
    return removed;
  }

  void _setBusy(bool value) {
    _busy = value;
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_realtimeSubscription?.cancel());
    _backend?.dispose();
    super.dispose();
  }
}
