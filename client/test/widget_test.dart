import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/app/app.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/in_memory_backend_adapter.dart';

void main() {
  testWidgets('WidgetSketchApp boots into local demo mode with all tabs',
      (WidgetTester tester) async {
    final controller = AppController(
      configStore: InMemoryServerConfigStore(),
      secureStorage: InMemorySecureStorage(),
      homeWidgetBridge: NoopHomeWidgetBridge(),
      backendFactory: (config) => InMemoryBackendAdapter(serverConfig: config),
    );

    await tester.pumpWidget(WidgetSketchApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('WidgetSketch'), findsOneWidget);
    expect(find.text('Zeichnen'), findsOneWidget);
    expect(find.text('Kreise'), findsOneWidget);
    expect(find.text('Widget'), findsOneWidget);
    expect(find.text('Server'), findsOneWidget);

    controller.dispose();
  });
}
