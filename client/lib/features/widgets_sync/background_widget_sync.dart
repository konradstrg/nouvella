import 'package:flutter/widgets.dart';
import 'package:nouvella/app/session_runtime.dart';

/// Headless Dart entry point invoked via Android WorkManager
/// (`HomeWidgetBackgroundReceiver`) both on periodic widget updates and when
/// the user taps the refresh icon on the home-screen widget.
///
/// Works 100 % self-hosted without requiring Firebase/FCM.
@pragma('vm:entry-point')
Future<void> widgetBackgroundCallback(Uri? uri) async {
  WidgetsFlutterBinding.ensureInitialized();

  final runtime = await SessionRuntimeFactory.createBackgroundFromDisk();
  if (runtime == null) {
    return;
  }

  try {
    await runtime.authService.initializeDevice();
    final circles = await runtime.backend.listCircles();
    var totalDecrypted = 0;
    var totalPruned = 0;

    for (final circle in circles) {
      final report = await runtime.syncService.syncCircle(
        circleId: circle.id,
        updateWidget: false,
      );
      totalDecrypted += report.decryptedCount;
      totalPruned += report.prunedExpiredCount;
    }

    if (totalDecrypted > 0 || totalPruned > 0) {
      await runtime.syncService.refreshWidgetFromStore(
        clearIfEmpty: totalPruned > 0,
      );
    }
  } catch (e) {
    debugPrint('WidgetSketch background sync failed: $e');
  } finally {
    await runtime.dispose();
  }
}
