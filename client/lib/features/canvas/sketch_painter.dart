import 'package:material_ui/material_ui.dart';
import 'package:nouvella/features/canvas/stroke_models.dart';

/// Renders normalized [DrawingStroke] paths onto any canvas size (editor,
/// inbox preview, or exported widget PNG), scaling stroke widths proportionally
/// relative to [referenceCanvasDimension].
class SketchPainter extends CustomPainter {
  const SketchPainter({
    required this.strokes,
    this.backgroundColor = const Color(0xFFFFFBF2),
    super.repaint,
  });

  /// Logical canvas side length (in dp) that `strokeWidth` values are authored
  /// against, ensuring consistent line thickness across widgets and screens.
  static const double referenceCanvasDimension = 360.0;

  final List<DrawingStroke> strokes;
  final Color backgroundColor;

  /// Helper that paints a single [stroke] (or active point list) onto [canvas].
  static void paintStroke(
    Canvas canvas,
    Size size, {
    required List<StrokePoint> points,
    required Color color,
    required double strokeWidth,
  }) {
    if (points.isEmpty) return;

    final scale = size.shortestSide > 0
        ? size.shortestSide / referenceCanvasDimension
        : 1.0;
    final effectiveWidth = (strokeWidth * scale).clamp(0.5, 64.0);

    if (points.length == 1) {
      final p = points.first;
      canvas.drawCircle(
        Offset(p.x * size.width, p.y * size.height),
        effectiveWidth / 2,
        Paint()
          ..color = color
          ..style = PaintingStyle.fill,
      );
      return;
    }

    final paint = Paint()
      ..color = color
      ..strokeWidth = effectiveWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final path = Path();
    final first = points.first;
    path.moveTo(first.x * size.width, first.y * size.height);
    for (var i = 1; i < points.length; i++) {
      final pt = points[i];
      path.lineTo(pt.x * size.width, pt.y * size.height);
    }
    canvas.drawPath(path, paint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bgPaint = Paint()..color = backgroundColor;
    canvas.drawRect(Offset.zero & size, bgPaint);

    for (final stroke in strokes) {
      paintStroke(
        canvas,
        size,
        points: stroke.points,
        color: stroke.color,
        strokeWidth: stroke.strokeWidth,
      );
    }
  }

  @override
  bool shouldRepaint(covariant SketchPainter oldDelegate) {
    return oldDelegate.strokes != strokes ||
        oldDelegate.backgroundColor != backgroundColor;
  }
}
