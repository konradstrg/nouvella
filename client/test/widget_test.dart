import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/features/circles/circle_name_store.dart';
import 'package:nouvella/features/e2ee/circle_key_store.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/in_memory_backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';

void main() {
  testWidgets('WidgetSketchApp shows self-hosting setup when unconfigured',
      (WidgetTester tester) async {
    final controller = AppController(
      configStore: InMemoryServerConfigStore(),
      secureStorage: InMemorySecureStorage(),
      circleKeyStore: InMemoryCircleKeyStore(),
      circleNameStore: InMemoryCircleNameStore(),
      localWidgetStore: InMemoryLocalWidgetStore(),
      homeWidgetBridge: NoopHomeWidgetBridge(),
      backendFactory: (config) => InMemoryBackendAdapter(serverConfig: config),
    );

    await tester.pumpWidget(WidgetSketchApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('WidgetSketch einrichten'), findsOneWidget);
    expect(find.text('Verbinden & Speichern'), findsOneWidget);

    // Entering explicit offline preview unlocks the full tab shell
    final offlineBtn = find.text('Ohne Server testen (Offline-Vorschau)');
    await tester.scrollUntilVisible(
      offlineBtn,
      200,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ).first,
    );
    await tester.tap(offlineBtn);
    await tester.pumpAndSettle();

    expect(find.text('WidgetSketch'), findsOneWidget);
    expect(find.text('Zeichnen'), findsOneWidget);
    expect(find.text('Kreise'), findsOneWidget);
    expect(find.text('Widget'), findsOneWidget);
    expect(find.text('Einstellungen'), findsOneWidget);

    controller.dispose();
  });

  testWidgets('WidgetSketchApp opens workspace directly when server is configured',
      (WidgetTester tester) async {
    final savedConfig = ServerConfig.custom(
      serverUrl: 'https://selfhosted.example.org',
      anonKey: 'sb_publishable_test_key_123456',
    );

    final controller = AppController(
      configStore: InMemoryServerConfigStore(initialConfig: savedConfig),
      secureStorage: InMemorySecureStorage(),
      circleKeyStore: InMemoryCircleKeyStore(),
      circleNameStore: InMemoryCircleNameStore(),
      localWidgetStore: InMemoryLocalWidgetStore(),
      homeWidgetBridge: NoopHomeWidgetBridge(),
      backendFactory: (config) => InMemoryBackendAdapter(serverConfig: config),
    );

    await tester.pumpWidget(WidgetSketchApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('WidgetSketch'), findsOneWidget);
    expect(find.text('Offline-Vorschau'), findsNothing);
    expect(find.text('Zeichnen'), findsOneWidget);
    expect(find.text('Kreise'), findsOneWidget);
    expect(controller.selectedCircle, isNotNull);

    // Regression test: creating a new circle via dialog must not crash on
    // TextEditingController disposal during the dialog pop animation.
    await tester.tap(find.text('Kreise'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Neu'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Familie');
    await tester.tap(find.text('Erstellen'));
    await tester.pumpAndSettle();

    expect(find.text('Familie'), findsOneWidget);
    expect(controller.selectedCircle?.localName, equals('Familie'));

    // Settings tab exposes Codeberg repository button and Flutter license page
    await tester.tap(find.text('Einstellungen'));
    await tester.pumpAndSettle();
    expect(find.text('Open Source'), findsOneWidget);
    expect(find.text('Codeberg'), findsOneWidget);
    expect(find.text('Open-Source-Lizenzen'), findsOneWidget);

    await tester.ensureVisible(find.text('Open-Source-Lizenzen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open-Source-Lizenzen'));
    await tester.pumpAndSettle();
    expect(find.byType(LicensePage), findsOneWidget);

    controller.dispose();
  });
}
