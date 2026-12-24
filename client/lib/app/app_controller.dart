import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/auth/auth_models.dart';
import 'package:nouvella/features/auth/auth_service.dart';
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

/// Central state controller coordinating self-hosted server configuration,
/// auth/device setup, circles & invites, E2EE send/sync, and local persistence.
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

  BackendAdapter? _backend;
  AuthService? _authService;
  RelaySyncService? _syncService;
  final Map<String, StreamSubscription<String>> _realtimeSubscriptions =
      <String, StreamSubscription<String>>{};

  ServerConfig? _serverConfig;
  bool _initialized = false;
  bool _busy = false;
  bool _offlinePreview = false;
  String? _statusMessage;
  List<Circle> _circles = const <Circle>[];
  String? _selectedCircleId;
  List<StoredWidgetMessage> _inboxMessages = const <StoredWidgetMessage>[];
  SyncReport? _lastSyncReport;
  final Map<String, PeerTrustEvaluation> _keyChangeAlertsByDevice =
      <String, PeerTrustEvaluation>{};

  bool get isInitialized => _initialized;
  bool get isBusy => _busy;
  ServerConfig? get serverConfig => _serverConfig;
  bool get hasActiveWorkspace => _serverConfig != null || _offlinePreview;
  bool get isOfflinePreview => _offlinePreview;
  bool get isConnected =>
      !_offlinePreview && _backend != null && _authService?.session != null;
  bool get isRealtimeActive => _realtimeSubscriptions.isNotEmpty;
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
  List<PeerTrustEvaluation> get keyChangeAlerts =>
      List<PeerTrustEvaluation>.unmodifiable(_keyChangeAlertsByDevice.values);
  PeerTrustStore get peerTrustStore => _peerTrustStore;

  Future<void> initialize() async {
    _setBusy(true);
    try {
      await _homeWidgetBridge.initialize();
      await _localWidgetStore.pruneExpired();
      _inboxMessages = await _localWidgetStore.listValid();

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
    final authService = AuthService(
      backend: candidateBackend,
      keyManager: _keyManager,
      secureStorage: _secureStorage,
    );
    final syncService = RelaySyncService(
      backend: candidateBackend,
      keyManager: _keyManager,
      cipherService: _cipherService,
      localStore: _localWidgetStore,
      widgetBridge: _homeWidgetBridge,
      peerTrustStore: _peerTrustStore,
    );

    List<Circle> loadedCircles;
    List<StoredWidgetMessage> loadedInbox;
    try {
      await authService.initializeDevice();
      loadedCircles =
          await _applyLocalCircleNames(await candidateBackend.listCircles());
      if (loadedCircles.isEmpty) {
        final defaultName = offline ? 'Offline-Kreis' : 'Mein Kreis';
        final defaultCircle =
            await candidateBackend.createCircle(localName: defaultName);
        await _circleNameStore.setName(defaultCircle.id, defaultName);
        loadedCircles = <Circle>[defaultCircle];
      }
      loadedInbox = await syncService.loadValidLocalMessages();
    } catch (_) {
      await candidateBackend.dispose();
      rethrow;
    }

    if (persistConfig && newServerConfig != null) {
      await _configStore.save(newServerConfig);
    }

    // Swap in the new runtime only after initialization & persistence succeeded
    final previousBackend = _backend;
    await _cancelAllRealtimeSubscriptions();

    _backend = candidateBackend;
    _authService = authService;
    _syncService = syncService;
    _offlinePreview = offline;
    if (newServerConfig != null) {
      _serverConfig = newServerConfig;
    } else if (offline) {
      _serverConfig = null;
    }

    _circles = loadedCircles;
    _selectedCircleId = loadedCircles.isNotEmpty ? loadedCircles.first.id : null;
    _inboxMessages = loadedInbox;
    _keyChangeAlertsByDevice.clear();
    _lastSyncReport = null;

    await _syncRealtimeSubscriptions();
    _statusMessage = offline
        ? 'Offline-Vorschau aktiv (keine Serververbindung).'
        : 'Verbunden mit ${candidateBackend.serverConfig.normalizedUrl}';

    if (previousBackend != null && !identical(previousBackend, candidateBackend)) {
      await previousBackend.dispose();
    }
  }

  Future<List<Circle>> _applyLocalCircleNames(List<Circle> circles) async {
    final savedNames = await _circleNameStore.loadAll();
    return circles
        .map((c) => savedNames.containsKey(c.id)
            ? c.copyWith(localName: savedNames[c.id])
            : c)
        .toList(growable: false);
  }

  Future<void> _cancelAllRealtimeSubscriptions() async {
    final subs = List<StreamSubscription<String>>.of(
      _realtimeSubscriptions.values,
    );
    _realtimeSubscriptions.clear();
    for (final sub in subs) {
      await sub.cancel();
    }
  }

  /// Ensures active realtime subscriptions exist for ALL circles the user
  /// belongs to (not only the currently selected circle).
  Future<void> _syncRealtimeSubscriptions() async {
    final backend = _backend;
    if (backend == null) {
      await _cancelAllRealtimeSubscriptions();
      return;
    }

    final targetIds = _circles.map((c) => c.id).toSet();

    // Cancel subscriptions for circles we no longer belong to
    final staleIds = _realtimeSubscriptions.keys
        .where((id) => !targetIds.contains(id))
        .toList(growable: false);
    for (final id in staleIds) {
      final sub = _realtimeSubscriptions.remove(id);
      await sub?.cancel();
    }

    // Add subscriptions for newly created/joined circles
    for (final circleId in targetIds) {
      if (_realtimeSubscriptions.containsKey(circleId)) continue;
      _realtimeSubscriptions[circleId] =
          backend.subscribeToCircleMessages(circleId).listen(
        (_) {
          unawaited(syncCircle(circleId));
        },
        onError: (_) {
          _realtimeSubscriptions.remove(circleId);
          notifyListeners();
        },
      );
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

  /// Validates, connects, and persists [config] transactionally: if connecting
  /// fails, neither the persisted config nor any currently active workspace is
  /// overwritten.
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
      await _cancelAllRealtimeSubscriptions();
      await _backend?.dispose();
      _backend = null;
      _authService = null;
      _syncService = null;
      _offlinePreview = false;
      _circles = const <Circle>[];
      _selectedCircleId = null;
      _lastSyncReport = null;
      _keyChangeAlertsByDevice.clear();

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

  void selectCircle(String circleId) {
    if (_selectedCircleId == circleId) return;
    _selectedCircleId = circleId;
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
      final trimmed = name.trim();
      final created = await backend.createCircle(localName: trimmed);
      await _circleNameStore.setName(created.id, trimmed);
      _circles = await _applyLocalCircleNames(await backend.listCircles());
      _selectedCircleId = created.id;
      await _syncRealtimeSubscriptions();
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
      _circles = await _applyLocalCircleNames(await backend.listCircles());
      _selectedCircleId = joinedCircleId;
      await _syncRealtimeSubscriptions();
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
          for (final alert in changed) {
            _keyChangeAlertsByDevice[alert.bundle.deviceId] = alert;
          }
          notifyListeners();
        }
      }
    } finally {
      _setBusy(false);
    }
  }

  Future<SyncReport?> syncCircle(
    String circleId, {
    bool forceFullSync = false,
  }) async {
    final localDevice = device;
    final syncService = _syncService;
    if (localDevice == null || syncService == null) {
      return null;
    }

    final report = await syncService.syncCircle(
      circleId: circleId,
      localDeviceId: localDevice.id,
      forceFullSync: forceFullSync,
    );
    _lastSyncReport = report;
    for (final alert in report.keyChangeAlerts) {
      _keyChangeAlertsByDevice[alert.bundle.deviceId] = alert;
    }
    _inboxMessages = await syncService.loadValidLocalMessages();
    notifyListeners();
    return report;
  }

  Future<SyncReport?> syncSelectedCircle({bool forceFullSync = false}) async {
    final circleId = _selectedCircleId;
    if (circleId == null) return null;
    return syncCircle(circleId, forceFullSync: forceFullSync);
  }

  /// Explicitly approves a peer device's new identity key after out-of-band
  /// fingerprint comparison, then performs a full resync to recover any
  /// previously blocked envelopes from that device.
  Future<void> acceptPeerKeyChange(PublicKeyBundle bundle) async {
    await _peerTrustStore.acceptKeyChange(bundle);
    _keyChangeAlertsByDevice.remove(bundle.deviceId);
    _syncService?.resetSyncCursor();
    notifyListeners();
    for (final circle in _circles) {
      await syncCircle(circle.id, forceFullSync: true);
    }
  }

  /// Rotates this device's X25519 prekey while preserving its Ed25519 identity
  /// key and republishes the newly signed key bundle.
  Future<PublicKeyBundle> rotateLocalPreKey() async {
    final auth = _authService;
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

  Future<int> pruneExpiredMessages() async {
    final removed = await _localWidgetStore.pruneExpired();
    if (removed > 0) {
      await _syncService?.refreshWidgetFromStore(clearIfEmpty: true);
    }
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
    unawaited(_cancelAllRealtimeSubscriptions());
    _backend?.dispose();
    super.dispose();
  }
}
