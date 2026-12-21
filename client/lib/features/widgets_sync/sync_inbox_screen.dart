import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/features/canvas/sketch_painter.dart';
import 'package:nouvella/features/canvas/stroke_models.dart';
import 'package:nouvella/shared/widgets/section_card.dart';

class SyncInboxScreen extends StatelessWidget {
  const SyncInboxScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final messages = controller.inboxMessages;
    final report = controller.lastSyncReport;
    final isAndroid =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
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
                      final pruned = await controller.pruneExpiredMessages();
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('$pruned abgelaufene Einträge entfernt.'),
                        ),
                      );
                    },
                    icon: const Icon(Icons.cleaning_services_outlined),
                    label: const Text('TTL prüfen'),
                  ),
                  if (isAndroid)
                    FilledButton.tonalIcon(
                      onPressed: () async {
                        final pinned = await controller.requestPinHomeWidget();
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
                  '${report.decryptedCount} entschlüsselt, '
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
            SectionCard(
              title: msg.payload.caption ?? 'Verschlüsselte Skizze',
              subtitle:
                  'Gültig bis ${msg.expiresAt.toLocal().toString().substring(0, 16)}',
              child: msg.payload.strokeDocumentJson != null
                  ? AspectRatio(
                      aspectRatio: 1.4,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: CustomPaint(
                          painter: SketchPainter(
                            strokes: DrawingDocument.fromJson(
                              msg.payload.strokeDocumentJson!,
                            ).strokes,
                          ),
                        ),
                      ),
                    )
                  : Text(msg.payload.caption ?? ''),
            ),
      ],
    );
  }
}
