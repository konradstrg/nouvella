import 'package:material_ui/material_ui.dart';
import 'package:nouvella/features/canvas/sketch_painter.dart';
import 'package:nouvella/features/canvas/stroke_models.dart';

/// Mutable, O(1)-append controller for interactive freehand drawing.
///
/// Appends touch points directly into an active buffer during pan gestures
/// rather than copying the entire point list per frame, and notifies painters
/// via [ChangeNotifier] so the surrounding form widgets never rebuild while
/// drawing.
class DrawingCanvasController extends ChangeNotifier {
  final List<DrawingStroke> _committedStrokes = <DrawingStroke>[];
  final List<DrawingStroke> _redoStrokes = <DrawingStroke>[];
  List<StrokePoint>? _activePoints;
  int _activeColorArgb = 0xFF1F2937;
  double _activeStrokeWidth = 5.0;

  List<DrawingStroke> get committedStrokes =>
      List<DrawingStroke>.unmodifiable(_committedStrokes);

  List<StrokePoint>? get activePoints => _activePoints;
  Color get activeColor => Color(_activeColorArgb);
  double get activeStrokeWidth => _activeStrokeWidth;

  bool get isDrawing => _activePoints != null;
  bool get hasStrokes =>
      _committedStrokes.isNotEmpty ||
      (_activePoints != null && _activePoints!.isNotEmpty);
  bool get canRedo => _redoStrokes.isNotEmpty;

  void startStroke(
    StrokePoint point, {
    required int colorArgb,
    required double strokeWidth,
  }) {
    _redoStrokes.clear();
    _activeColorArgb = colorArgb;
    _activeStrokeWidth = strokeWidth;
    _activePoints = <StrokePoint>[point];
    notifyListeners();
  }

  void appendPoint(StrokePoint point) {
    final active = _activePoints;
    if (active == null) return;
    // Skip duplicate identical quantized samples
    if (active.isNotEmpty) {
      final last = active.last;
      if ((last.x - point.x).abs() < 0.0005 &&
          (last.y - point.y).abs() < 0.0005) {
        return;
      }
    }
    active.add(point);
    notifyListeners();
  }

  void endStroke() {
    final active = _activePoints;
    if (active == null) return;
    if (active.isNotEmpty) {
      _committedStrokes.add(
        DrawingStroke(
          points: List<StrokePoint>.unmodifiable(active),
          colorArgb: _activeColorArgb,
          strokeWidth: _activeStrokeWidth,
        ),
      );
    }
    _activePoints = null;
    notifyListeners();
  }

  void undo() {
    if (_activePoints != null) {
      _activePoints = null;
      notifyListeners();
      return;
    }
    if (_committedStrokes.isEmpty) return;
    _redoStrokes.add(_committedStrokes.removeLast());
    notifyListeners();
  }

  void redo() {
    if (_redoStrokes.isEmpty) return;
    _committedStrokes.add(_redoStrokes.removeLast());
    notifyListeners();
  }

  void clear() {
    if (_committedStrokes.isEmpty &&
        _redoStrokes.isEmpty &&
        _activePoints == null) {
      return;
    }
    _committedStrokes.clear();
    _redoStrokes.clear();
    _activePoints = null;
    notifyListeners();
  }

  DrawingDocument toDocument({
    int backgroundColorArgb = 0xFFFFFBF2,
    String? caption,
  }) {
    final allStrokes = <DrawingStroke>[
      ..._committedStrokes,
      if (_activePoints != null && _activePoints!.isNotEmpty)
        DrawingStroke(
          points: List<StrokePoint>.unmodifiable(_activePoints!),
          colorArgb: _activeColorArgb,
          strokeWidth: _activeStrokeWidth,
        ),
    ];
    final trimmedCaption = caption?.trim();
    return DrawingDocument(
      strokes: List<DrawingStroke>.unmodifiable(allStrokes),
      backgroundColorArgb: backgroundColorArgb,
      caption: (trimmedCaption == null || trimmedCaption.isEmpty)
          ? null
          : trimmedCaption,
    );
  }
}

/// Self-contained 1:1 interactive drawing surface wrapped in a [RepaintBoundary]
/// so touch updates repaint only the canvas layer.
///
/// Uses a raw [Listener] (tracking a single active pointer ID) instead of a
/// gesture-arena pan recognizer so strokes and dots begin immediately on touch
/// down without ever competing with scroll gestures.
class DrawingCanvas extends StatefulWidget {
  const DrawingCanvas({
    super.key,
    required this.controller,
    required this.selectedColor,
    required this.strokeWidth,
    this.backgroundColor = const Color(0xFFFFFBF2),
  });

  final DrawingCanvasController controller;
  final Color selectedColor;
  final double strokeWidth;
  final Color backgroundColor;

  @override
  State<DrawingCanvas> createState() => _DrawingCanvasState();
}

class _DrawingCanvasState extends State<DrawingCanvas> {
  int? _activePointerId;

  StrokePoint _normalize(Offset localPosition, Size canvasSize) {
    final nx = (localPosition.dx / canvasSize.width).clamp(0.0, 1.0);
    final ny = (localPosition.dy / canvasSize.height).clamp(0.0, 1.0);
    return StrokePoint(x: nx, y: ny);
  }

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 1,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: RepaintBoundary(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final canvasSize = Size(
                constraints.maxWidth,
                constraints.maxHeight,
              );
              return Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (event) {
                  if (_activePointerId != null) return;
                  _activePointerId = event.pointer;
                  widget.controller.startStroke(
                    _normalize(event.localPosition, canvasSize),
                    colorArgb: widget.selectedColor.toARGB32(),
                    strokeWidth: widget.strokeWidth,
                  );
                },
                onPointerMove: (event) {
                  if (event.pointer != _activePointerId) return;
                  widget.controller.appendPoint(
                    _normalize(event.localPosition, canvasSize),
                  );
                },
                onPointerUp: (event) {
                  if (event.pointer != _activePointerId) return;
                  _activePointerId = null;
                  widget.controller.endStroke();
                },
                onPointerCancel: (event) {
                  if (event.pointer != _activePointerId) return;
                  _activePointerId = null;
                  widget.controller.endStroke();
                },
                child: CustomPaint(
                  painter: _LiveDrawingPainter(
                    controller: widget.controller,
                    backgroundColor: widget.backgroundColor,
                  ),
                  size: Size.infinite,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _LiveDrawingPainter extends CustomPainter {
  _LiveDrawingPainter({
    required this.controller,
    required this.backgroundColor,
  }) : super(repaint: controller);

  final DrawingCanvasController controller;
  final Color backgroundColor;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = backgroundColor);

    for (final stroke in controller.committedStrokes) {
      SketchPainter.paintStroke(
        canvas,
        size,
        points: stroke.points,
        color: stroke.color,
        strokeWidth: stroke.strokeWidth,
      );
    }

    final active = controller.activePoints;
    if (active != null && active.isNotEmpty) {
      SketchPainter.paintStroke(
        canvas,
        size,
        points: active,
        color: controller.activeColor,
        strokeWidth: controller.activeStrokeWidth,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _LiveDrawingPainter oldDelegate) {
    return oldDelegate.controller != controller ||
        oldDelegate.backgroundColor != backgroundColor;
  }
}
