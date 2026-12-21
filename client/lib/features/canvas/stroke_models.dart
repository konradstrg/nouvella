import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

/// A single normalized point (`0.0..1.0` relative to canvas dimensions) so
/// sketches scale cleanly across different widget aspect ratios & screen sizes.
class StrokePoint {
  const StrokePoint({required this.x, required this.y});

  final double x;
  final double y;

  Map<String, dynamic> toJson() => {
        'x': double.parse(x.toStringAsFixed(4)),
        'y': double.parse(y.toStringAsFixed(4)),
      };

  factory StrokePoint.fromJson(Map<String, dynamic> json) => StrokePoint(
        x: (json['x'] as num).toDouble(),
        y: (json['y'] as num).toDouble(),
      );
}

/// One continuous freehand stroke on the sketch canvas.
class DrawingStroke {
  const DrawingStroke({
    required this.points,
    required this.colorArgb,
    required this.strokeWidth,
  });

  final List<StrokePoint> points;
  final int colorArgb;
  final double strokeWidth;

  Color get color => Color(colorArgb);

  DrawingStroke copyWithPoint(StrokePoint point) => DrawingStroke(
        points: <StrokePoint>[...points, point],
        colorArgb: colorArgb,
        strokeWidth: strokeWidth,
      );

  Map<String, dynamic> toJson() => {
        'color': colorArgb,
        'width': double.parse(strokeWidth.toStringAsFixed(2)),
        'points': points.map((p) => p.toJson()).toList(growable: false),
      };

  factory DrawingStroke.fromJson(Map<String, dynamic> json) => DrawingStroke(
        colorArgb: (json['color'] as num).toInt(),
        strokeWidth: (json['width'] as num).toDouble(),
        points: (json['points'] as List<dynamic>)
            .map((e) => StrokePoint.fromJson(e as Map<String, dynamic>))
            .toList(growable: false),
      );
}

/// Complete vector sketch document exported as JSON before local E2EE encryption.
class DrawingDocument {
  const DrawingDocument({
    required this.strokes,
    required this.backgroundColorArgb,
    this.caption,
    this.schemaVersion = 1,
  });

  final List<DrawingStroke> strokes;
  final int backgroundColorArgb;
  final String? caption;
  final int schemaVersion;

  bool get isEmpty => strokes.isEmpty && (caption == null || caption!.trim().isEmpty);

  Map<String, dynamic> toJson() => {
        'v': schemaVersion,
        'bg': backgroundColorArgb,
        if (caption != null && caption!.trim().isNotEmpty) 'caption': caption!.trim(),
        'strokes': strokes.map((s) => s.toJson()).toList(growable: false),
      };

  Uint8List toUtf8JsonBytes() => Uint8List.fromList(utf8.encode(jsonEncode(toJson())));

  factory DrawingDocument.fromJson(Map<String, dynamic> json) => DrawingDocument(
        schemaVersion: (json['v'] as num?)?.toInt() ?? 1,
        backgroundColorArgb: (json['bg'] as num?)?.toInt() ?? 0xFFFFFBF2,
        caption: json['caption'] as String?,
        strokes: (json['strokes'] as List<dynamic>? ?? const <dynamic>[])
            .map((e) => DrawingStroke.fromJson(e as Map<String, dynamic>))
            .toList(growable: false),
      );
}
