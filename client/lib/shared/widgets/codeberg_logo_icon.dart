import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Vector icon rendering the Codeberg iceberg emblem using the ambient
/// [IconTheme] color (no external SVG dependency required).
class CodebergLogoIcon extends StatelessWidget {
  const CodebergLogoIcon({
    super.key,
    this.size = 18,
    this.color,
  });

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final effectiveColor =
        color ?? IconTheme.of(context).color ?? Theme.of(context).colorScheme.onSurface;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _CodebergLogoPainter(color: effectiveColor),
      ),
    );
  }
}

class _CodebergLogoPainter extends CustomPainter {
  const _CodebergLogoPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final scale = s / 24.0;
    canvas.save();
    canvas.scale(scale, scale);

    final rect = const Rect.fromLTWH(0, 0, 24, 24);

    // 1. Outer circular sky framing the iceberg peak
    final leftAngle = math.atan2(19.2 - 12.0, 2.4 - 12.0);
    final rightAngle = math.atan2(19.2 - 12.0, 21.6 - 12.0);
    final sweepAngle = (2 * math.pi) - (leftAngle - rightAngle);

    final skyPath = Path()
      ..arcTo(rect, leftAngle, sweepAngle, true)
      ..lineTo(12.0, 6.0)
      ..close();

    canvas.drawPath(
      skyPath,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );

    // 2. Shaded right facet of the iceberg curving along the lower-right rim
    final facetStartAngle = math.atan2(20.1 - 12.0, 20.8 - 12.0);
    final facetEndAngle = math.atan2(23.8 - 12.0, 14.0 - 12.0);
    final facetPath = Path()
      ..moveTo(12.0, 6.8)
      ..lineTo(20.8, 20.1)
      ..arcTo(rect, facetStartAngle, facetEndAngle - facetStartAngle, false)
      ..close();

    canvas.drawPath(
      facetPath,
      Paint()
        ..color = color.withValues(alpha: 0.45)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CodebergLogoPainter oldDelegate) =>
      oldDelegate.color != color;
}
