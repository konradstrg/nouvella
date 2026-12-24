import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/auth/auth_service.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/e2ee/peer_trust_store.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';
import 'package:nouvella/features/widgets_sync/relay_sync_service.dart';
import 'package:nouvella/features/widgets_sync/supabase_backend_adapter.dart';

/// Wired runtime dependency container for a connected backend session.
///
/// Shared by both the foreground [AppController] and the headless
/// `widgetBackgroundCallback` so both paths use identical cryptographic,
/// trust-store, and sync configuration.
class SessionRuntime {
  const SessionRuntime({
    required this.backend,
    required this.authService,
    required this.syncService,
    required this.keyManager,
    required this.cipherService,
    required this.peerTrustStore,
    required this.localWidgetStore,
    required this.homeWidgetBridge,
  });

  final BackendAdapter backend;
  final AuthService authService;
  final RelaySyncService syncService;
  final KeyManager keyManager;
  final CipherService cipherService;
  final PeerTrustStore peerTrustStore;
  final LocalWidgetStore localWidgetStore;
  final HomeWidgetBridge homeWidgetBridge;

  Future<void> dispose() => backend.dispose();
}

/// Composition root creating [SessionRuntime] instances for foreground and
/// headless background sync execution.
class SessionRuntimeFactory {
  const SessionRuntimeFactory._();

  static SessionRuntime createForBackend({
    required BackendAdapter backend,
    required SecureStorage secureStorage,
    required KeyManager keyManager,
    required CipherService cipherService,
    required PeerTrustStore peerTrustStore,
    required LocalWidgetStore localWidgetStore,
    required HomeWidgetBridge homeWidgetBridge,
  }) {
    final authService = AuthService(
      backend: backend,
      keyManager: keyManager,
      secureStorage: secureStorage,
    );
    final syncService = RelaySyncService(
      backend: backend,
      keyManager: keyManager,
      cipherService: cipherService,
      localStore: localWidgetStore,
      widgetBridge: homeWidgetBridge,
      peerTrustStore: peerTrustStore,
    );
    return SessionRuntime(
      backend: backend,
      authService: authService,
      syncService: syncService,
      keyManager: keyManager,
      cipherService: cipherService,
      peerTrustStore: peerTrustStore,
      localWidgetStore: localWidgetStore,
      homeWidgetBridge: homeWidgetBridge,
    );
  }

  /// Creates a standalone [SessionRuntime] from persisted disk configuration
  /// for headless background widget refreshes. Returns `null` if no server is
  /// configured.
  static Future<SessionRuntime?> createBackgroundFromDisk({
    ServerConfigStore? configStore,
    SecureStorage? secureStorage,
    HomeWidgetBridge? homeWidgetBridge,
  }) async {
    final store = configStore ?? SharedPrefsServerConfigStore();
    final config = await store.load();
    if (config == null) {
      return null;
    }

    final storage = secureStorage ?? FlutterSecureStorageAdapter();
    final backend = SupabaseBackendAdapter(
      serverConfig: config,
      sessionStorage: storage,
    );
    final bridge =
        homeWidgetBridge ?? const NativeHomeWidgetBridge(registerCallback: false);
    await bridge.initialize();

    return createForBackend(
      backend: backend,
      secureStorage: storage,
      keyManager: SecureKeyManager(storage: storage),
      cipherService: X25519AesGcmCipherService(),
      peerTrustStore: SharedPrefsPeerTrustStore(),
      localWidgetStore: FileLocalWidgetStore(),
      homeWidgetBridge: bridge,
    );
  }
}
