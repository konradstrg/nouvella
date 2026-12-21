import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:nouvella/features/canvas/sketch_painter.dart';
import 'package:nouvella/features/canvas/stroke_models.dart';

/// Exported local sketch artifacts ready for E2EE encryption or local widget rendering.
class ExportedSketch {
  const ExportedSketch({
    required this.document,
    required this.strokeJsonBytes,
    required this.pngBytes,
  });

  final DrawingDocument document;
  final Uint8List strokeJsonBytes;
  final Uint8List pngBytes;
}

/// Exports a [DrawingDocument] to both compact Stroke-JSON and a bounded PNG
/// image suitable for iOS WidgetKit (strict 30 MB memory limit) and Android Glance.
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

  /// Exports both Stroke-JSON and rendered PNG bytes for local E2EE pipeline testing.
  Future<ExportedSketch> exportAll(
    DrawingDocument document, {
    int width = 512,
    int height = 512,
  }) async {
    final jsonBytes = document.toUtf8JsonBytes();
    final pngBytes = await renderToPngBytes(
      document,
      width: width,
      height: height,
    );
    return ExportedSketch(
      document: document,
      strokeJsonBytes: jsonBytes,
      pngBytes: pngBytes,
    );
  }
}
