import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/auth/auth_service.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/circle_key_store.dart';
import 'package:nouvella/features/widgets_sync/backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';
import 'package:nouvella/features/widgets_sync/relay_sync_service.dart';
import 'package:nouvella/features/widgets_sync/supabase_backend_adapter.dart';

/// Wired runtime dependency container for a connected backend session.
///
/// Shared by both the foreground [AppController] and the headless
/// `widgetBackgroundCallback` so both paths use identical encryption and sync
/// configuration.
class SessionRuntime {
  const SessionRuntime({
    required this.backend,
    required this.authService,
    required this.syncService,
    required this.circleKeyStore,
    required this.cipherService,
    required this.localWidgetStore,
    required this.homeWidgetBridge,
  });

  final BackendAdapter backend;
  final AuthService authService;
  final RelaySyncService syncService;
  final CircleKeyStore circleKeyStore;
  final CipherService cipherService;
  final LocalWidgetStore localWidgetStore;
  final HomeWidgetBridge homeWidgetBridge;

  Future<void> dispose() => backend.dispose();
}

/// Composition root creating [SessionRuntime] instances for foreground and
/// headless background widget sync execution.
class SessionRuntimeFactory {
  const SessionRuntimeFactory._();

  static SessionRuntime createForBackend({
    required BackendAdapter backend,
    required SecureStorage secureStorage,
    required CircleKeyStore circleKeyStore,
    required CipherService cipherService,
    required LocalWidgetStore localWidgetStore,
    required HomeWidgetBridge homeWidgetBridge,
  }) {
    final authService = AuthService(
      backend: backend,
      secureStorage: secureStorage,
    );
    final syncService = RelaySyncService(
      backend: backend,
      circleKeyStore: circleKeyStore,
      cipherService: cipherService,
      localStore: localWidgetStore,
      widgetBridge: homeWidgetBridge,
    );
    return SessionRuntime(
      backend: backend,
      authService: authService,
      syncService: syncService,
      circleKeyStore: circleKeyStore,
      cipherService: cipherService,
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
      circleKeyStore: SecureCircleKeyStore(storage: storage),
      cipherService: AesGcmCipherService(),
      localWidgetStore: FileLocalWidgetStore(),
      homeWidgetBridge: bridge,
    );
  }
}
