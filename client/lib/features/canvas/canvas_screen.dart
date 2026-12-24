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
  static const List<Color> _palette = <Color>[
    Color(0xFF1F2937),
    Color(0xFFE11D48),
    Color(0xFF2563EB),
    Color(0xFF059669),
    Color(0xFFD97706),
    Color(0xFF7C3AED),
  ];

  final DrawingCanvasController _canvasController = DrawingCanvasController();
  Color _selectedColor = _palette.first;
  double _strokeWidth = 5.0;
  final TextEditingController _captionController = TextEditingController();
  bool _isDrawing = false;

  @override
  void initState() {
    super.initState();
    _canvasController.addListener(_onDrawingStateChanged);
  }

  void _onDrawingStateChanged() {
    if (_canvasController.isDrawing != _isDrawing && mounted) {
      setState(() => _isDrawing = _canvasController.isDrawing);
    }
  }

  @override
  void dispose() {
    _canvasController.removeListener(_onDrawingStateChanged);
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
          content: Text('Bitte erst zeichnen oder eine Kurznachricht eingeben.'),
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

    try {
      await widget.controller.sendPayloadToSelectedCircle(payload);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('An den Kreis gesendet.')),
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

    return ListView(
      padding: const EdgeInsets.all(16),
      // Prevent vertical scroll gestures from stealing active freehand strokes
      physics: _isDrawing ? const NeverScrollableScrollPhysics() : null,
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
                        : 'Kreis: ${activeCircle.localName}',
                    style: theme.textTheme.titleSmall,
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
                    onPressed: _canvasController.hasStrokes
                        ? _canvasController.undo
                        : null,
                    tooltip: 'Rückgängig',
                    icon: const Icon(Icons.undo),
                  ),
                  IconButton(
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
        const SizedBox(height: 8),
        DrawingCanvas(
          controller: _canvasController,
          selectedColor: _selectedColor,
          strokeWidth: _strokeWidth,
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            for (final color in _palette)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTap: () => setState(() => _selectedColor = color),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _selectedColor == color
                            ? theme.colorScheme.primary
                            : theme.colorScheme.outlineVariant,
                        width: _selectedColor == color ? 3 : 1.5,
                      ),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: Slider(
                value: _strokeWidth,
                min: 2,
                max: 16,
                label: _strokeWidth.round().toString(),
                onChanged: (v) => setState(() => _strokeWidth = v),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _captionController,
          maxLength: 140,
          decoration: const InputDecoration(
            labelText: 'Kurznachricht (optional)',
            border: OutlineInputBorder(),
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
    );
  }
}
