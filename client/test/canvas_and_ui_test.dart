import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/core/storage/secure_storage.dart';
import 'package:nouvella/core/utils/format_helpers.dart';
import 'package:nouvella/features/canvas/canvas_screen.dart';
import 'package:nouvella/features/canvas/drawing_canvas.dart';
import 'package:nouvella/features/canvas/stroke_models.dart';
import 'package:nouvella/features/circles/circle_name_store.dart';
import 'package:nouvella/features/e2ee/circle_key_store.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';
import 'package:nouvella/features/widgets_sync/home_widget_bridge.dart';
import 'package:nouvella/features/widgets_sync/in_memory_backend_adapter.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';
import 'package:nouvella/features/widgets_sync/sync_inbox_screen.dart';

// Valid 1x1 transparent PNG
const String _samplePngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

void main() {
  group('Format helpers', () {
    test('shortId safely handles short and long strings without RangeError', () {
      expect(shortId('abc'), equals('abc'));
      expect(shortId('12345678'), equals('12345678'));
      expect(shortId('1234567890'), equals('12345678…'));
      expect(shortId('1234567890', maxLength: 6, ellipsis: false), equals('123456'));
    });

    test('formatCompactLocalDateTime produces German DD.MM.YYYY, HH:MM Uhr format', () {
      final formatted = formatCompactLocalDateTime(DateTime(2026, 4, 5, 9, 7));
      expect(formatted, equals('05.04.2026, 09:07 Uhr'));
    });
  });

  group('DrawingCanvasController', () {
    test('records strokes, skips jitter duplicates, supports undo and clear', () {
      final controller = DrawingCanvasController();
      expect(controller.hasStrokes, isFalse);
      expect(controller.isDrawing, isFalse);

      controller.startStroke(
        const StrokePoint(x: 0.1, y: 0.2),
        colorArgb: 0xFF1F2937,
        strokeWidth: 5.0,
      );
      expect(controller.isDrawing, isTrue);
      expect(controller.hasStrokes, isTrue);

      // Jitter duplicate within 0.0005 threshold is ignored
      controller.appendPoint(const StrokePoint(x: 0.1001, y: 0.2001));
      expect(controller.activePoints?.length, equals(1));

      controller.appendPoint(const StrokePoint(x: 0.5, y: 0.6));
      expect(controller.activePoints?.length, equals(2));

      controller.endStroke();
      expect(controller.isDrawing, isFalse);
      expect(controller.committedStrokes.length, equals(1));

      final doc = controller.toDocument(caption: '  Hallo  ');
      expect(doc.caption, equals('Hallo'));
      expect(doc.strokes.length, equals(1));
      expect(doc.strokes.first.points.length, equals(2));

      controller.undo();
      expect(controller.hasStrokes, isFalse);
      expect(controller.canRedo, isTrue);

      controller.redo();
      expect(controller.hasStrokes, isTrue);
      expect(controller.canRedo, isFalse);
      expect(controller.committedStrokes.length, equals(1));

      // Starting a new stroke after undo clears the redo history
      controller.undo();
      expect(controller.canRedo, isTrue);
      controller.startStroke(
        const StrokePoint(x: 0.2, y: 0.2),
        colorArgb: 0xFFE11D48,
        strokeWidth: 4.0,
      );
      expect(controller.canRedo, isFalse);
      controller.clear();
      expect(controller.hasStrokes, isFalse);
      expect(controller.canRedo, isFalse);
      expect(controller.isDrawing, isFalse);

      controller.dispose();
    });

    testWidgets(
        'CanvasScreen is non-scrollable and draws vertical strokes reliably',
        (WidgetTester tester) async {
      final appController = AppController(
        configStore: InMemoryServerConfigStore(
          initialConfig: ServerConfig.custom(
            serverUrl: 'https://selfhosted.example.org',
            anonKey: 'sb_publishable_test_key_123456',
          ),
        ),
        secureStorage: InMemorySecureStorage(),
        circleKeyStore: InMemoryCircleKeyStore(),
        circleNameStore: InMemoryCircleNameStore(),
        localWidgetStore: InMemoryLocalWidgetStore(),
        homeWidgetBridge: NoopHomeWidgetBridge(),
        backendFactory: (cfg) => InMemoryBackendAdapter(serverConfig: cfg),
      );
      await appController.initialize();
      await appController.createCircle('Familie');

      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CanvasScreen(controller: appController),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The drawing screen must not scroll vertically; only the color bar scrolls horizontally
      expect(find.byType(ListView), findsNothing);
      final colorScrollView = tester.widget<SingleChildScrollView>(
        find.byType(SingleChildScrollView),
      );
      expect(colorScrollView.scrollDirection, equals(Axis.horizontal));
      expect(find.text('Familie'), findsOneWidget);
      expect(find.text('Deine Botschaft (optional)'), findsOneWidget);
      expect(find.textContaining('Kreis:'), findsNothing);

      final canvasFinder = find.byType(DrawingCanvas);
      expect(canvasFinder, findsOneWidget);

      // Vertical drag must be captured as a stroke (enabling Undo)
      final undoFinder = find.widgetWithIcon(IconButton, Icons.undo);
      final redoFinder = find.widgetWithIcon(IconButton, Icons.redo);
      final eraserFinder = find.byTooltip('Radiergummi');
      expect(tester.widget<IconButton>(undoFinder).onPressed, isNull);
      expect(tester.widget<IconButton>(redoFinder).onPressed, isNull);
      expect(eraserFinder, findsOneWidget);

      await tester.drag(canvasFinder, const Offset(0, 120));
      await tester.pumpAndSettle();

      expect(tester.widget<IconButton>(undoFinder).onPressed, isNotNull);
      expect(tester.widget<IconButton>(redoFinder).onPressed, isNull);

      // Undo enables Redo, and Redo restores the stroke
      await tester.tap(undoFinder);
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(undoFinder).onPressed, isNull);
      expect(tester.widget<IconButton>(redoFinder).onPressed, isNotNull);

      await tester.tap(redoFinder);
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(undoFinder).onPressed, isNotNull);
      expect(tester.widget<IconButton>(redoFinder).onPressed, isNull);

      // Toggling eraser switches active drawing color to canvas background
      await tester.tap(eraserFinder);
      await tester.pumpAndSettle();
      final canvasWithEraser = tester.widget<DrawingCanvas>(canvasFinder);
      expect(
        canvasWithEraser.selectedColor,
        equals(canvasWithEraser.backgroundColor),
      );

      // Clear stroke, send a message, and verify circle-named confirmation SnackBar
      await tester.tap(find.widgetWithIcon(IconButton, Icons.delete_outline));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Hallo!');
      await tester.tap(find.text('Senden'));
      await tester.pumpAndSettle();
      expect(find.text('An Familie gesendet.'), findsOneWidget);

      appController.dispose();
    });
  });

  group('SyncInboxScreen rendering', () {
    testWidgets('renders 1:1 vector sketch and PNG image messages without error',
        (WidgetTester tester) async {
      final store = InMemoryLocalWidgetStore();
      final now = DateTime.now().toUtc();
      const doc = DrawingDocument(
        strokes: <DrawingStroke>[
          DrawingStroke(
            points: <StrokePoint>[
              StrokePoint(x: 0.1, y: 0.1),
              StrokePoint(x: 0.9, y: 0.9),
            ],
            colorArgb: 0xFF2563EB,
            strokeWidth: 6,
          ),
        ],
        backgroundColorArgb: 0xFFE0F2FE,
        caption: 'Vektor-Skizze',
      );

      await store.saveAll([
        StoredWidgetMessage(
          messageId: 'msg-vector',
          circleId: 'circle-1',
          senderDeviceId: 'dev-1',
          payload: DecryptedPayload(
            type: SketchPayloadType.vectorSketch,
            createdAt: now.add(const Duration(seconds: 2)),
            caption: 'Vektor-Skizze',
            strokeDocumentJson: doc.toJson(),
          ),
          receivedAt: now,
          expiresAt: now.add(const Duration(days: 5)),
        ),
        StoredWidgetMessage(
          messageId: 'msg-png',
          circleId: 'circle-1',
          senderDeviceId: 'dev-1',
          payload: DecryptedPayload(
            type: SketchPayloadType.pngImage,
            createdAt: now.add(const Duration(seconds: 1)),
            caption: 'PNG-Skizze',
            pngBytesBase64: _samplePngBase64,
          ),
          receivedAt: now,
          expiresAt: now.add(const Duration(days: 5)),
        ),
      ]);

      final controller = AppController(
        configStore: InMemoryServerConfigStore(
          initialConfig: ServerConfig.custom(
            serverUrl: 'https://selfhosted.example.org',
            anonKey: 'sb_publishable_test_key_123456',
          ),
        ),
        secureStorage: InMemorySecureStorage(),
        circleKeyStore: InMemoryCircleKeyStore(),
        circleNameStore: InMemoryCircleNameStore(),
        localWidgetStore: store,
        homeWidgetBridge: NoopHomeWidgetBridge(),
        backendFactory: (cfg) => InMemoryBackendAdapter(serverConfig: cfg),
      );
      await controller.initialize();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SyncInboxScreen(controller: controller),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Vektor-Skizze'), findsOneWidget);

      // Verify 1:1 AspectRatio for rendered sketch previews
      final aspectRatios = tester.widgetList<AspectRatio>(find.byType(AspectRatio));
      expect(aspectRatios, isNotEmpty);
      for (final ar in aspectRatios) {
        expect(ar.aspectRatio, equals(1.0));
      }

      // Scroll down to PNG card and confirm Image.memory renders
      await tester.scrollUntilVisible(
        find.text('PNG-Skizze'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('PNG-Skizze'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(base64Decode(_samplePngBase64), isA<Uint8List>());

      controller.dispose();
    });
  });
}
