import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/features/canvas/canvas_export.dart';
import 'package:nouvella/features/canvas/sketch_painter.dart';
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

  final List<DrawingStroke> _strokes = <DrawingStroke>[];
  DrawingStroke? _activeStroke;
  Color _selectedColor = _palette.first;
  double _strokeWidth = 5.0;
  final TextEditingController _captionController = TextEditingController();
  final CanvasExporter _exporter = const CanvasExporter();
  String? _pipelineTestSummary;

  @override
  void dispose() {
    _captionController.dispose();
    super.dispose();
  }

  DrawingDocument _buildDocument() {
    return DrawingDocument(
      strokes: List<DrawingStroke>.unmodifiable(_strokes),
      backgroundColorArgb: 0xFFFFFBF2,
      caption: _captionController.text.trim().isEmpty
          ? null
          : _captionController.text.trim(),
    );
  }

  StrokePoint _normalize(Offset localPosition, Size canvasSize) {
    final nx = (localPosition.dx / canvasSize.width).clamp(0.0, 1.0);
    final ny = (localPosition.dy / canvasSize.height).clamp(0.0, 1.0);
    return StrokePoint(x: nx, y: ny);
  }

  void _undo() {
    if (_strokes.isEmpty) return;
    setState(() => _strokes.removeLast());
  }

  void _clear() {
    setState(() {
      _strokes.clear();
      _activeStroke = null;
      _pipelineTestSummary = null;
    });
  }

  Future<void> _runLocalE2eeRoundtripTest() async {
    final doc = _buildDocument();
    if (doc.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Zeichne zuerst etwas oder gib eine Notiz ein.')),
      );
      return;
    }

    try {
      final exported = await _exporter.exportAll(doc, width: 320, height: 320);
      final localPair = await widget.controller.keyManager.getOrCreateDeviceKeyPair();
      final payload = DecryptedPayload(
        type: SketchPayloadType.vectorSketch,
        createdAt: DateTime.now().toUtc(),
        caption: doc.caption,
        strokeDocumentJson: doc.toJson(),
      );

      final envelope = await widget.controller.cipherService.encryptEnvelope(
        payload: payload,
        circleId: widget.controller.selectedCircleId ?? 'local-self-test',
        senderDeviceId: widget.controller.device?.id ?? 'local-device',
        recipientDeviceId: widget.controller.device?.id ?? 'local-device',
        recipientPublicKeyBase64: localPair.preKeyPublicBase64,
        senderKeyPair: localPair,
      );

      final decrypted = await widget.controller.cipherService.decryptEnvelope(
        envelope: envelope,
        recipientKeyPair: localPair,
        expectedSenderIdentityPublicKeyBase64: localPair.identityPublicKeyBase64,
      );

      if (!mounted) return;
      setState(() {
        _pipelineTestSummary =
            'E2EE-Selbsttest OK: Stroke-JSON ${exported.strokeJsonBytes.length} B, '
            'PNG ${exported.pngBytes.length} B, Ciphertext ${envelope.ciphertextBase64.length} Zeichen, '
            'entschlüsselte Striche: ${(decrypted.strokeDocumentJson?['strokes'] as List?)?.length ?? 0}.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _pipelineTestSummary = 'E2EE-Selbsttest fehlgeschlagen: $e');
    }
  }

  Future<void> _sendToCircle() async {
    final doc = _buildDocument();
    if (doc.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Bitte erst zeichnen oder eine Kurznachricht eingeben.')),
      );
      return;
    }

    final payload = DecryptedPayload(
      type: _strokes.isEmpty
          ? SketchPayloadType.textNote
          : SketchPayloadType.vectorSketch,
      createdAt: DateTime.now().toUtc(),
      caption: doc.caption,
      strokeDocumentJson: _strokes.isEmpty ? null : doc.toJson(),
    );

    try {
      final recipients =
          await widget.controller.sendPayloadToSelectedCircle(payload);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Verschlüsselt gesendet ($recipients Geräte-Envelope${recipients == 1 ? '' : 's'}).',
          ),
        ),
      );
      _clear();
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
    final activeCircle = widget.controller.selectedCircle;
    final theme = Theme.of(context);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            const Icon(Icons.lock, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                activeCircle == null
                    ? 'Kein Kreis ausgewählt'
                    : 'Zielkreis: ${activeCircle.localName} (E2EE)',
                style: theme.textTheme.titleSmall,
              ),
            ),
            IconButton(
              onPressed: _strokes.isEmpty ? null : _undo,
              tooltip: 'Rückgängig',
              icon: const Icon(Icons.undo),
            ),
            IconButton(
              onPressed: _strokes.isEmpty ? null : _clear,
              tooltip: 'Leeren',
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ),
        const SizedBox(height: 8),
        AspectRatio(
          aspectRatio: 1,
          child: Card(
            clipBehavior: Clip.antiAlias,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final canvasSize = Size(
                  constraints.maxWidth,
                  constraints.maxHeight,
                );
                return GestureDetector(
                  onPanStart: (details) {
                    final pt = _normalize(details.localPosition, canvasSize);
                    final stroke = DrawingStroke(
                      points: <StrokePoint>[pt],
                      colorArgb: _selectedColor.toARGB32(),
                      strokeWidth: _strokeWidth,
                    );
                    setState(() {
                      _activeStroke = stroke;
                      _strokes.add(stroke);
                    });
                  },
                  onPanUpdate: (details) {
                    if (_activeStroke == null || _strokes.isEmpty) return;
                    final pt = _normalize(details.localPosition, canvasSize);
                    final updated = _activeStroke!.copyWithPoint(pt);
                    setState(() {
                      _activeStroke = updated;
                      _strokes[_strokes.length - 1] = updated;
                    });
                  },
                  onPanEnd: (_) => _activeStroke = null,
                  child: CustomPaint(
                    painter: SketchPainter(strokes: _strokes),
                    size: Size.infinite,
                  ),
                );
              },
            ),
          ),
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
                            : Colors.transparent,
                        width: 3,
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
            labelText: 'Kurznachricht (wird E2EE mitverschlüsselt)',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _runLocalE2eeRoundtripTest,
                icon: const Icon(Icons.verified_user_outlined),
                label: const Text('E2EE-Selbsttest'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                onPressed: widget.controller.isBusy ? null : _sendToCircle,
                icon: const Icon(Icons.send),
                label: const Text('Verschlüsselt senden'),
              ),
            ),
          ],
        ),
        if (_pipelineTestSummary != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.secondaryContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _pipelineTestSummary!,
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ],
    );
  }
}
