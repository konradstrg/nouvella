import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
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
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.groups_outlined, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: ListenableBuilder(
                  listenable: widget.controller.circlesController,
                  builder: (context, _) {
                    final activeCircle = widget.controller.selectedCircle;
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
                listenable: _canvasController,
                builder: (context, _) => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      isSelected: _isErasing,
                      style: _isErasing
                          ? IconButton.styleFrom(
                              backgroundColor:
                                  theme.colorScheme.primaryContainer,
                              foregroundColor:
                                  theme.colorScheme.onPrimaryContainer,
                            )
                          : null,
                      onPressed: () =>
                          setState(() => _isErasing = !_isErasing),
                      tooltip: 'Radiergummi',
                      icon: const _EraserIcon(size: 20),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: _canvasController.hasStrokes
                          ? _canvasController.undo
                          : null,
                      tooltip: 'Rückgängig',
                      icon: const Icon(Icons.undo),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: _canvasController.canRedo
                          ? _canvasController.redo
                          : null,
                      tooltip: 'Wiederholen',
                      icon: const Icon(Icons.redo),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: _canvasController.hasStrokes
                          ? _canvasController.clear
                          : null,
                      tooltip: 'Leeren',
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                ),
              ),
            ],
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
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < _palette.length; i++)
                  Padding(
                    padding: EdgeInsets.only(
                      right: i == _palette.length - 1 ? 0 : 8,
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(18),
                      onTap: () => setState(() {
                        _selectedColor = _palette[i];
                        _isErasing = false;
                      }),
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: _palette[i],
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: !_isErasing && _selectedColor == _palette[i]
                                ? theme.colorScheme.primary
                                : theme.colorScheme.outlineVariant,
                            width: !_isErasing && _selectedColor == _palette[i]
                                ? 3
                                : 1.5,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: Center(
                  child: Container(
                    width: _strokeWidth.clamp(4.0, 18.0),
                    height: _strokeWidth.clamp(4.0, 18.0),
                    decoration: BoxDecoration(
                      color: _activeDrawingColor,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _isErasing
                            ? theme.colorScheme.primary
                            : theme.colorScheme.outlineVariant,
                        width: _isErasing ? 1.5 : 1,
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: 16,
                    ),
                  ),
                  child: Slider(
                    value: _strokeWidth,
                    min: 2,
                    max: 16,
                    label: _strokeWidth.round().toString(),
                    onChanged: (v) => setState(() => _strokeWidth = v),
                  ),
                ),
              ),
            ],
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
