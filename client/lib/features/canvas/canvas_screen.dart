import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/app/circles_controller.dart';
import 'package:nouvella/features/canvas/drawing_canvas.dart';
import 'package:nouvella/features/canvas/stroke_models.dart';
import 'package:nouvella/features/e2ee/encrypted_envelope.dart';

class CanvasScreen extends StatefulWidget {
  const CanvasScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<CanvasScreen> createState() => _CanvasScreenState();
}

class _CanvasScreenState extends State<CanvasScreen> {
  static const Color _canvasBackgroundColor = Color(0xFFFFFBF2);

  static const List<Color> _palette = <Color>[
    Color(0xFF1F2937),
    Color(0xFF6B7280),
    Color(0xFF78350F),
    Color(0xFFB45309),
    Color(0xFFD97706),
    Color(0xFFEAB308),
    Color(0xFFEA580C),
    Color(0xFFE11D48),
    Color(0xFFEC4899),
    Color(0xFF7C3AED),
    Color(0xFF4F46E5),
    Color(0xFF2563EB),
    Color(0xFF0284C7),
    Color(0xFF0D9488),
    Color(0xFF059669),
    Color(0xFF65A30D),
  ];

  final DrawingCanvasController _canvasController = DrawingCanvasController();
  Color _selectedColor = _palette.first;
  bool _isErasing = false;
  double _strokeWidth = 5.0;
  final TextEditingController _captionController = TextEditingController();

  Color get _activeDrawingColor =>
      _isErasing ? _canvasBackgroundColor : _selectedColor;

  @override
  void dispose() {
    _canvasController.dispose();
    _captionController.dispose();
    super.dispose();
  }

  DrawingDocument _buildDocument() =>
      _canvasController.toDocument(caption: _captionController.text);

  Future<void> _sendToCircle() async {
    final doc = _buildDocument();
    if (doc.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Bitte erst zeichnen oder eine Botschaft eingeben.'),
        ),
      );
      return;
    }

    final payload = DecryptedPayload(
      type: doc.strokes.isEmpty
          ? SketchPayloadType.textNote
          : SketchPayloadType.vectorSketch,
      createdAt: DateTime.now().toUtc(),
      caption: doc.caption,
      strokeDocumentJson: doc.strokes.isEmpty ? null : doc.toJson(),
    );

    final circleName = widget.controller.selectedCircle?.localName;
    try {
      await widget.controller.sendPayloadToSelectedCircle(payload);
      if (!mounted) return;
      final confirmation = circleName != null && circleName.trim().isNotEmpty
          ? 'An $circleName gesendet.'
          : 'Gesendet.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(confirmation)),
      );
      _canvasController.clear();
      _captionController.clear();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Senden fehlgeschlagen: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _CanvasToolbar(
            circlesController: widget.controller.circlesController,
            canvasController: _canvasController,
            isErasing: _isErasing,
            onToggleEraser: () => setState(() => _isErasing = !_isErasing),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: Center(
              child: DrawingCanvas(
                controller: _canvasController,
                selectedColor: _activeDrawingColor,
                strokeWidth: _strokeWidth,
                backgroundColor: _canvasBackgroundColor,
              ),
            ),
          ),
          const SizedBox(height: 10),
          _ColorPaletteBar(
            palette: _palette,
            selectedColor: _selectedColor,
            isErasing: _isErasing,
            onSelectColor: (color) => setState(() {
              _selectedColor = color;
              _isErasing = false;
            }),
          ),
          const SizedBox(height: 4),
          _StrokeWidthBar(
            strokeWidth: _strokeWidth,
            activeColor: _activeDrawingColor,
            isErasing: _isErasing,
            onChanged: (v) => setState(() => _strokeWidth = v),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _captionController,
            maxLength: 140,
            decoration: const InputDecoration(
              labelText: 'Deine Botschaft (optional)',
              border: OutlineInputBorder(),
              isDense: true,
              counterText: '',
            ),
          ),
          const SizedBox(height: 8),
          ListenableBuilder(
            listenable: widget.controller,
            builder: (context, _) => FilledButton.icon(
              onPressed: widget.controller.isBusy ? null : _sendToCircle,
              icon: const Icon(Icons.send),
              label: const Text('Senden'),
            ),
          ),
        ],
      ),
    );
  }
}

class _CanvasToolbar extends StatelessWidget {
  const _CanvasToolbar({
    required this.circlesController,
    required this.canvasController,
    required this.isErasing,
    required this.onToggleEraser,
  });

  final CirclesController circlesController;
  final DrawingCanvasController canvasController;
  final bool isErasing;
  final VoidCallback onToggleEraser;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        const Icon(Icons.groups_outlined, size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: ListenableBuilder(
            listenable: circlesController,
            builder: (context, _) {
              final activeCircle = circlesController.selectedCircle;
              return Text(
                activeCircle == null
                    ? 'Kein Kreis ausgewählt'
                    : activeCircle.localName,
                style: theme.textTheme.titleSmall,
                overflow: TextOverflow.ellipsis,
              );
            },
          ),
        ),
        ListenableBuilder(
          listenable: canvasController,
          builder: (context, _) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                isSelected: isErasing,
                style: isErasing
                    ? IconButton.styleFrom(
                        backgroundColor: theme.colorScheme.primaryContainer,
                        foregroundColor: theme.colorScheme.onPrimaryContainer,
                      )
                    : null,
                onPressed: onToggleEraser,
                tooltip: 'Radiergummi',
                icon: const _EraserIcon(size: 20),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed:
                    canvasController.hasStrokes ? canvasController.undo : null,
                tooltip: 'Rückgängig',
                icon: const Icon(Icons.undo),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed:
                    canvasController.canRedo ? canvasController.redo : null,
                tooltip: 'Wiederholen',
                icon: const Icon(Icons.redo),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed:
                    canvasController.hasStrokes ? canvasController.clear : null,
                tooltip: 'Leeren',
                icon: const Icon(Icons.delete_outline),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ColorPaletteBar extends StatelessWidget {
  const _ColorPaletteBar({
    required this.palette,
    required this.selectedColor,
    required this.isErasing,
    required this.onSelectColor,
  });

  final List<Color> palette;
  final Color selectedColor;
  final bool isErasing;
  final ValueChanged<Color> onSelectColor;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < palette.length; i++)
            Padding(
              padding: EdgeInsets.only(right: i == palette.length - 1 ? 0 : 8),
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: () => onSelectColor(palette[i]),
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: palette[i],
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: !isErasing && selectedColor == palette[i]
                          ? colorScheme.primary
                          : colorScheme.outlineVariant,
                      width: !isErasing && selectedColor == palette[i]
                          ? 3
                          : 1.5,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StrokeWidthBar extends StatelessWidget {
  const _StrokeWidthBar({
    required this.strokeWidth,
    required this.activeColor,
    required this.isErasing,
    required this.onChanged,
  });

  final double strokeWidth;
  final Color activeColor;
  final bool isErasing;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        SizedBox(
          width: 24,
          height: 24,
          child: Center(
            child: Container(
              width: strokeWidth.clamp(4.0, 18.0),
              height: strokeWidth.clamp(4.0, 18.0),
              decoration: BoxDecoration(
                color: activeColor,
                shape: BoxShape.circle,
                border: Border.all(
                  color: isErasing
                      ? colorScheme.primary
                      : colorScheme.outlineVariant,
                  width: isErasing ? 1.5 : 1,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            ),
            child: Slider(
              value: strokeWidth,
              min: 2,
              max: 16,
              label: strokeWidth.round().toString(),
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }
}

/// Crisp vector eraser icon using the ambient [IconTheme] color.
class _EraserIcon extends StatelessWidget {
  const _EraserIcon({this.size = 20});

  final double size;

  @override
  Widget build(BuildContext context) {
    final color = IconTheme.of(context).color ??
        Theme.of(context).colorScheme.onSurface;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _EraserIconPainter(color: color),
      ),
    );
  }
}

class _EraserIconPainter extends CustomPainter {
  const _EraserIconPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide / 24.0;
    canvas.save();
    canvas.scale(s, s);

    final strokePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // Angled eraser block outline
    final body = Path()
      ..moveTo(15.2, 4.3)
      ..lineTo(20.5, 9.6)
      ..lineTo(10.6, 19.5)
      ..lineTo(6.3, 19.5)
      ..lineTo(3.5, 16.7)
      ..close();
    canvas.drawPath(body, strokePaint);

    // Dividing line between eraser halves
    canvas.drawLine(const Offset(9.4, 10.1), const Offset(14.7, 15.4), strokePaint);

    // Ground baseline
    canvas.drawLine(const Offset(10.6, 19.5), const Offset(20.5, 19.5), strokePaint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _EraserIconPainter oldDelegate) =>
      oldDelegate.color != color;
}
