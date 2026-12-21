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

/// Central state controller coordinating server config, auth/device setup,
/// circles, E2EE send/sync, and voluntary supporter status.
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
        _localWidgetStore = localWidgetStore ?? InMemoryLocalWidgetStore(),
        _homeWidgetBridge = homeWidgetBridge ?? const NativeHomeWidgetBridge(),
        supporterBillingService =
            supporterBillingService ?? MockSupporterBillingService(),
        _backendFactory = backendFactory ?? _defaultBackendFactory {
    _keyManager = keyManager ?? SecureKeyManager(storage: _secureStorage);
  }

  final ServerConfigStore _configStore;
  final SecureStorage _secureStorage;
  late final KeyManager _keyManager;
  final CipherService _cipherService;
  final LocalWidgetStore _localWidgetStore;
  final HomeWidgetBridge _homeWidgetBridge;
  final SupporterBillingService supporterBillingService;
  final BackendAdapterFactory _backendFactory;

  BackendAdapter? _backend;
  AuthService? _authService;
  RelaySyncService? _syncService;

  ServerConfig _serverConfig = ServerConfig.defaults();
  bool _initialized = false;
  bool _busy = false;
  String? _statusMessage;
  List<Circle> _circles = const <Circle>[];
  String? _selectedCircleId;
  List<StoredWidgetMessage> _inboxMessages = const <StoredWidgetMessage>[];
  SyncReport? _lastSyncReport;

  bool get isInitialized => _initialized;
  bool get isBusy => _busy;
  ServerConfig get serverConfig => _serverConfig;
  bool get isLocalDemoMode => _backend is InMemoryBackendAdapter;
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

  static BackendAdapter _defaultBackendFactory(ServerConfig config) {
    if (config.isPlaceholderDemo) {
      return InMemoryBackendAdapter(serverConfig: config);
    }
    return SupabaseBackendAdapter(serverConfig: config);
  }

  Future<void> initialize() async {
    _setBusy(true);
    try {
      await _homeWidgetBridge.initialize();
      _serverConfig = await _configStore.load();
      await _wireBackend(_serverConfig);
      _initialized = true;
    } catch (e) {
      _statusMessage = 'Initialisierung fehlgeschlagen: $e';
    } finally {
      _setBusy(false);
    }
  }

  Future<void> _wireBackend(ServerConfig config) async {
    await _backend?.dispose();

    final backend = _backendFactory(config);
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

    await authService.initializeDevice();
    _circles = await backend.listCircles();
    if (_circles.isEmpty && isLocalDemoMode) {
      final demoCircle = await backend.createCircle(localName: 'Paar / Demo-Kreis');
      _circles = <Circle>[demoCircle];
    }
    _selectedCircleId = _circles.isNotEmpty ? _circles.first.id : null;
    _inboxMessages = await syncService.loadValidLocalMessages();
    _statusMessage = isLocalDemoMode
        ? 'Lokaler Demo-Modus aktiv (Custom Supabase-URL in den Einstellungen konfigurierbar).'
        : 'Verbunden mit ${config.normalizedUrl}';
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
      await _wireBackend(config);
    } finally {
      _setBusy(false);
    }
  }

  Future<void> resetServerConfigToDefault() async {
    _setBusy(true);
    try {
      _serverConfig = await _configStore.resetToDefault();
      await _wireBackend(_serverConfig);
    } finally {
      _setBusy(false);
    }
  }

  void selectCircle(String circleId) {
    _selectedCircleId = circleId;
    notifyListeners();
  }

  Future<Circle> createCircle(String name) async {
    final backend = _backend;
    if (backend == null) {
      throw StateError('App noch nicht initialisiert.');
    }
    _setBusy(true);
    try {
      final created = await backend.createCircle(localName: name.trim());
      _circles = await backend.listCircles();
      _selectedCircleId = created.id;
      return created;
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
    final syncService = _syncService;
    if (syncService == null) return 0;
    final removed = await syncService.pruneExpiredLocalMessages();
    _inboxMessages = await syncService.loadValidLocalMessages();
    notifyListeners();
    return removed;
  }

  void _setBusy(bool value) {
    _busy = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _backend?.dispose();
    super.dispose();
  }
}
