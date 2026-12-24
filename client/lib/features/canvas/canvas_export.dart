import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:nouvella/features/canvas/sketch_painter.dart';
import 'package:nouvella/features/canvas/stroke_models.dart';

/// Renders a [DrawingDocument] into a bounded PNG image suitable for iOS
/// WidgetKit (strict 30 MB memory limit) and Android AppWidgets.
class CanvasExporter {
  const CanvasExporter();

  /// Renders [document] into a PNG byte buffer of [width]x[height] pixels.
  Future<Uint8List> renderToPngBytes(
    DrawingDocument document, {
    int width = 512,
    int height = 512,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final size = Size(width.toDouble(), height.toDouble());

    final painter = SketchPainter(
      strokes: document.strokes,
      backgroundColor: Color(document.backgroundColorArgb),
    );
    painter.paint(canvas, size);

    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        throw StateError('PNG-Rendering lieferte keine Bilddaten.');
      }
      return byteData.buffer.asUint8List();
    } finally {
      image.dispose();
      picture.dispose();
    }
  }
}
