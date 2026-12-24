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
    Color(0xFFFFFBF2),
  ];

  final DrawingCanvasController _canvasController = DrawingCanvasController();
  Color _selectedColor = _palette.first;
  double _strokeWidth = 5.0;
  final TextEditingController _captionController = TextEditingController();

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
                      onPressed: _canvasController.hasStrokes
                          ? _canvasController.undo
                          : null,
                      tooltip: 'Rückgängig',
                      icon: const Icon(Icons.undo),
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
                selectedColor: _selectedColor,
                strokeWidth: _strokeWidth,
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
                      onTap: () => setState(() => _selectedColor = _palette[i]),
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: _palette[i],
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _selectedColor == _palette[i]
                                ? theme.colorScheme.primary
                                : theme.colorScheme.outlineVariant,
                            width: _selectedColor == _palette[i] ? 3 : 1.5,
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
                      color: _selectedColor,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: theme.colorScheme.outlineVariant,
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
