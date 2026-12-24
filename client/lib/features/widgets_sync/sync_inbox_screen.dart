import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/utils/format_helpers.dart';
import 'package:nouvella/features/canvas/sketch_painter.dart';
import 'package:nouvella/features/canvas/stroke_models.dart';
import 'package:nouvella/features/widgets_sync/local_widget_store.dart';
import 'package:nouvella/shared/widgets/section_card.dart';

class SyncInboxScreen extends StatelessWidget {
  const SyncInboxScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final messages = controller.inboxMessages;
        final report = controller.lastSyncReport;
        final keyChangeAlerts = controller.keyChangeAlerts;

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (keyChangeAlerts.isNotEmpty)
              SectionCard(
                title: 'Sicherheitswarnung (${keyChangeAlerts.length})',
                subtitle:
                    'Mindestens ein Kontakt-Gerät hat seinen Identitätsschlüssel geändert.',
                child: const Text(
                  'Nachrichten dieses Geräts werden blockiert, bis du den neuen '
                  'Fingerprint im Tab „Kreise“ überprüft und akzeptiert hast.',
                ),
              ),
            SectionCard(
              title: 'Widget-Sync & TTL-Bereinigung',
              subtitle:
                  'Holt verschlüsselte Envelopes ab, entschlüsselt lokal und aktualisiert das Home-Widget',
              trailing: controller.isRealtimeActive
                  ? const Chip(
                      avatar: Icon(Icons.bolt, size: 16),
                      label: Text('Live-Sync'),
                    )
                  : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: controller.isBusy
                            ? null
                            : () => controller.syncSelectedCircle(),
                        icon: const Icon(Icons.sync),
                        label: const Text('Jetzt synchronisieren'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final pruned =
                              await controller.pruneExpiredMessages();
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content:
                                  Text('$pruned abgelaufene Einträge entfernt.'),
                            ),
                          );
                        },
                        icon: const Icon(Icons.cleaning_services_outlined),
                        label: const Text('TTL prüfen'),
                      ),
                      if (isAndroid)
                        FilledButton.tonalIcon(
                          onPressed: () async {
                            final pinned =
                                await controller.requestPinHomeWidget();
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  pinned
                                      ? 'Widget-Anfrage an deinen Launcher gesendet.'
                                      : 'Bitte füge „WidgetSketch“ manuell über den Home-Screen hinzu.',
                                ),
                              ),
                            );
                          },
                          icon: const Icon(Icons.add_to_home_screen),
                          label: const Text('Auf Home-Screen legen'),
                        ),
                    ],
                  ),
                  if (report != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      'Letzter Sync: ${report.fetchedEnvelopes} geholt, '
                      '${report.decryptedCount} neu entschlüsselt, '
                      '${report.prunedExpiredCount} abgelaufen entfernt, '
                      'Widget aktualisiert: ${report.widgetUpdated ? 'ja' : 'nein'}.',
                    ),
                  ],
                ],
              ),
            ),
            if (messages.isEmpty)
              const SectionCard(
                title: 'Noch keine empfangenen Skizzen',
                child: Text(
                  'Zeichne im Tab „Zeichnen“ eine Skizze und sende sie an deinen Kreis, '
                  'um die lokale E2EE-Pipeline und Widget-Vorschau direkt zu testen.',
                ),
              )
            else
              for (final msg in messages)
                _InboxMessageCard(
                  key: ValueKey<String>(msg.messageId),
                  message: msg,
                ),
          ],
        );
      },
    );
  }
}

/// Caches decoded [DrawingDocument] or PNG bytes for a single inbox item so
/// list scrolls and sibling updates avoid repeated JSON/Base64 decoding.
class _InboxMessageCard extends StatefulWidget {
  const _InboxMessageCard({
    super.key,
    required this.message,
  });

  final StoredWidgetMessage message;

  @override
  State<_InboxMessageCard> createState() => _InboxMessageCardState();
}

class _InboxMessageCardState extends State<_InboxMessageCard> {
  DrawingDocument? _cachedDocument;
  Uint8List? _cachedPngBytes;

  @override
  void initState() {
    super.initState();
    _decodePayload();
  }

  @override
  void didUpdateWidget(covariant _InboxMessageCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.messageId != widget.message.messageId) {
      _decodePayload();
    }
  }

  void _decodePayload() {
    _cachedDocument = null;
    _cachedPngBytes = null;
    final payload = widget.message.payload;
    if (payload.pngBytesBase64 != null && payload.pngBytesBase64!.isNotEmpty) {
      try {
        _cachedPngBytes = base64Decode(payload.pngBytesBase64!);
      } catch (_) {}
    }
    if (_cachedPngBytes == null && payload.strokeDocumentJson != null) {
      try {
        _cachedDocument = DrawingDocument.fromJson(payload.strokeDocumentJson!);
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final msg = widget.message;
    Widget content;

    if (_cachedPngBytes != null) {
      content = AspectRatio(
        aspectRatio: 1,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.memory(
            _cachedPngBytes!,
            fit: BoxFit.cover,
            gaplessPlayback: true,
          ),
        ),
      );
    } else if (_cachedDocument != null) {
      content = AspectRatio(
        aspectRatio: 1,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: RepaintBoundary(
            child: CustomPaint(
              painter: SketchPainter(
                strokes: _cachedDocument!.strokes,
                backgroundColor: Color(_cachedDocument!.backgroundColorArgb),
              ),
            ),
          ),
        ),
      );
    } else {
      content = Text(msg.payload.caption ?? '');
    }

    return SectionCard(
      title: msg.payload.caption ?? 'Verschlüsselte Skizze',
      subtitle: 'Gültig bis ${formatCompactLocalDateTime(msg.expiresAt)}',
      child: content,
    );
  }
}
