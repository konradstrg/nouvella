import 'package:flutter/widgets.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/auth/auth_service.dart';
import 'package:nouvella/features/e2ee/cipher_service.dart';
import 'package:nouvella/features/e2ee/key_manager.dart';
import 'package:nouvella/features/e2ee/peer_trust_store.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';
import 'package:nouvella/features/widgets_sync/relay_sync_service.dart';
import 'package:nouvella/features/widgets_sync/supabase_backend_adapter.dart';

/// Headless Dart entry point invoked by Android `HomeWidgetBackgroundService`
/// (and iOS interactive widget intents) when the user taps the refresh button
/// on the home-screen widget.
///
/// Works 100 % self-hosted without requiring Firebase/FCM.
@pragma('vm:entry-point')
Future<void> widgetBackgroundCallback(Uri? uri) async {
  WidgetsFlutterBinding.ensureInitialized();

  final configStore = SharedPrefsServerConfigStore();
  final config = await configStore.load();
  if (config == null) {
    return;
  }

  final secureStorage = FlutterSecureStorageAdapter();
  final backend = SupabaseBackendAdapter(
    serverConfig: config,
    sessionStorage: secureStorage,
  );
  try {
    final keyManager = SecureKeyManager(storage: secureStorage);
    final cipherService = X25519AesGcmCipherService();
    final localStore = FileLocalWidgetStore();
    const widgetBridge = NativeHomeWidgetBridge(registerCallback: false);

    await widgetBridge.initialize();

    final authService = AuthService(
      backend: backend,
      keyManager: keyManager,
      secureStorage: secureStorage,
    );
    final identity = await authService.initializeDevice();

    final syncService = RelaySyncService(
      backend: backend,
      keyManager: keyManager,
      cipherService: cipherService,
      localStore: localStore,
      widgetBridge: widgetBridge,
      peerTrustStore: SharedPrefsPeerTrustStore(),
    );

    final circles = await backend.listCircles();
    var totalPruned = 0;
    for (final circle in circles) {
      final report = await syncService.syncCircle(
        circleId: circle.id,
        localDeviceId: identity.device.id,
        updateWidget: false,
      );
      totalPruned += report.prunedExpiredCount;
    }
    await syncService.refreshWidgetFromStore(clearIfEmpty: totalPruned > 0);
  } catch (e) {
    debugPrint('WidgetSketch background sync failed: $e');
  } finally {
    await backend.dispose();
  }
}
