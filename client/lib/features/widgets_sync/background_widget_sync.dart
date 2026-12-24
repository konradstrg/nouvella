import 'package:flutter/widgets.dart';
import 'package:nouvella/app/session_runtime.dart';

/// Headless Dart entry point invoked by Android `HomeWidgetBackgroundService`
/// (and iOS interactive widget intents) when the user taps the refresh button
/// on the home-screen widget.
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
    final identity = await runtime.authService.initializeDevice();
    final circles = await runtime.backend.listCircles();
    var totalPruned = 0;

    for (final circle in circles) {
      final report = await runtime.syncService.syncCircle(
        circleId: circle.id,
        localDeviceId: identity.device.id,
        updateWidget: false,
      );
      totalPruned += report.prunedExpiredCount;
    }

    await runtime.syncService.refreshWidgetFromStore(
      clearIfEmpty: totalPruned > 0,
    );
  } catch (e) {
    debugPrint('WidgetSketch background sync failed: $e');
  } finally {
    await runtime.dispose();
  }
}
