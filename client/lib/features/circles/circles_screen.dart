import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/utils/format_helpers.dart';
import 'package:nouvella/features/circles/circle_models.dart';
import 'package:nouvella/shared/widgets/section_card.dart';

class CirclesScreen extends StatelessWidget {
  const CirclesScreen({super.key, required this.controller});

  final AppController controller;

  Future<void> _showCreateCircleDialog(BuildContext context) async {
    final createdName = await showDialog<String>(
      context: context,
      builder: (_) => const _TextInputDialog(
        title: 'Neuen Kreis erstellen',
        labelText: 'Lokaler Name (z. B. Familie, Partner:in, WG)',
        helperText: 'Wird lokal gehalten – der Server sieht nur eine UUID.',
        confirmLabel: 'Erstellen',
      ),
    );

    if (createdName == null || createdName.isEmpty) return;
    try {
      await controller.createCircle(createdName);
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Kreis konnte nicht erstellt werden: $e')),
      );
    }
  }

  Future<void> _createAndShowInvite(BuildContext context) async {
    try {
      final invite = await controller.createInviteForSelectedCircle();
      if (!context.mounted) return;
      final token = invite.shareText;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Einladungs-Token (24 h gültig)'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Teile diesen Token per Messenger oder persönlich. '
                'Er enthält den Einladungscode und den lokalen AES-256-Kreisschlüssel '
                '(der Server sieht keinen von beiden):',
              ),
              const SizedBox(height: 12),
              SelectableText(
                token,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontFamily: 'monospace',
                    ),
              ),
            ],
          ),
          actions: [
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: token));
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Einladungs-Token kopiert.')),
                );
              },
              icon: const Icon(Icons.copy),
              label: const Text('Kopieren'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Fertig'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Einladung fehlgeschlagen: $e')),
      );
    }
  }

  Future<void> _showJoinByInviteDialog(BuildContext context) async {
    final rawToken = await showDialog<String>(
      context: context,
      builder: (_) => const _TextInputDialog(
        title: 'Kreis per Token beitreten',
        labelText: 'Einladungs-Token',
        hintText: 'ABCD-EFGH-JKLM#...',
        helperText: 'Enthält Einladungscode und lokalen Kreis-Schlüssel.',
        confirmLabel: 'Beitreten',
        textCapitalization: TextCapitalization.none,
      ),
    );

    if (rawToken == null || rawToken.isEmpty) return;
    try {
      await controller.joinCircleByInvite(rawToken);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Kreis erfolgreich beigetreten!')),
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Beitritt fehlgeschlagen: $e')),
      );
    }
  }

  Future<void> _showRenameCircleDialog(
    BuildContext context,
    Circle circle,
  ) async {
    final renamed = await showDialog<String>(
      context: context,
      builder: (_) => _TextInputDialog(
        title: 'Kreis umbenennen',
        labelText: 'Neuer lokaler Name',
        helperText:
            'Wird nur lokal gespeichert – der Server sieht keinen Klartext.',
        confirmLabel: 'Speichern',
        initialValue: circle.localName,
      ),
    );
    if (renamed == null || renamed.isEmpty) return;
    await controller.renameCircle(circle.id, renamed);
  }

  Future<void> _confirmRemoveCircle(
    BuildContext context,
    Circle circle, {
    required bool isOwner,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(isOwner ? 'Kreis löschen?' : 'Kreis verlassen?'),
        content: Text(
          isOwner
              ? '„${circle.localName}“ wird für alle Mitglieder dauerhaft vom Server gelöscht.'
              : 'Du verlässt „${circle.localName}“ und erhältst keine weiteren Skizzen daraus.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Abbrechen'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(isOwner ? 'Löschen' : 'Verlassen'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      if (isOwner) {
        await controller.deleteCircle(circle.id);
      } else {
        await controller.leaveCircle(circle.id);
      }
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Aktion fehlgeschlagen: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final circles = controller.circles;
        final selectedCircle = controller.selectedCircle;

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SectionCard(
              title: 'Kreise (Paare, Familie, Freunde)',
              subtitle:
                  'AES-256-GCM pro Kreis – der Server sieht nur verschlüsselte Daten',
              trailing: FilledButton.tonalIcon(
                onPressed: () => _showCreateCircleDialog(context),
                icon: const Icon(Icons.add),
                label: const Text('Neu'),
              ),
              child: circles.isEmpty
                  ? const Text(
                      'Noch keine Kreise vorhanden. Erstelle einen neuen Kreis oder tritt per Token bei.',
                    )
                  : Column(
                      children: [
                        for (final circle in circles)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              circle.id == controller.selectedCircleId
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                            ),
                            title: Text(circle.localName),
                            subtitle: Text(
                              '${circle.members.length} Mitglied(er) • ID: ${shortId(circle.id)}',
                            ),
                            trailing: PopupMenuButton<String>(
                              tooltip: 'Kreis-Optionen',
                              onSelected: (action) {
                                if (action == 'rename') {
                                  _showRenameCircleDialog(context, circle);
                                } else if (action == 'remove') {
                                  final isOwner = circle.createdBy ==
                                      controller.session?.userId;
                                  _confirmRemoveCircle(
                                    context,
                                    circle,
                                    isOwner: isOwner,
                                  );
                                }
                              },
                              itemBuilder: (_) {
                                final isOwner = circle.createdBy ==
                                    controller.session?.userId;
                                return <PopupMenuEntry<String>>[
                                  const PopupMenuItem<String>(
                                    value: 'rename',
                                    child: Text('Umbenennen (lokal)'),
                                  ),
                                  PopupMenuItem<String>(
                                    value: 'remove',
                                    child: Text(
                                      isOwner
                                          ? 'Kreis löschen'
                                          : 'Kreis verlassen',
                                    ),
                                  ),
                                ];
                              },
                            ),
                            onTap: () => controller.selectCircle(circle.id),
                          ),
                      ],
                    ),
            ),
            SectionCard(
              title: 'Einladungen',
              subtitle: selectedCircle == null
                  ? 'Wähle einen Kreis oder tritt per Token bei'
                  : 'Aktiver Kreis: ${selectedCircle.localName}',
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: selectedCircle == null || controller.isBusy
                        ? null
                        : () => _createAndShowInvite(context),
                    icon: const Icon(Icons.qr_code_2),
                    label: const Text('Einladung erstellen'),
                  ),
                  OutlinedButton.icon(
                    onPressed: controller.isBusy
                        ? null
                        : () => _showJoinByInviteDialog(context),
                    icon: const Icon(Icons.group_add_outlined),
                    label: const Text('Per Token beitreten'),
                  ),
                ],
              ),
            ),
            SectionCard(
              title: 'Mein Gerät',
              subtitle: 'Anonyme Geräte-ID für deinen Relay-Server',
              child: SelectableText(
                'Device-ID: ${controller.device?.id ?? '-'}',
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Self-contained dialog owning its [TextEditingController] lifecycle so the
/// controller is only disposed after the dialog route exit animation completes.
class _TextInputDialog extends StatefulWidget {
  const _TextInputDialog({
    required this.title,
    required this.labelText,
    required this.confirmLabel,
    this.initialValue = '',
    this.hintText,
    this.helperText,
    this.textCapitalization = TextCapitalization.sentences,
  });

  final String title;
  final String labelText;
  final String confirmLabel;
  final String initialValue;
  final String? hintText;
  final String? helperText;
  final TextCapitalization textCapitalization;

  @override
  State<_TextInputDialog> createState() => _TextInputDialogState();
}

class _TextInputDialogState extends State<_TextInputDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: widget.textCapitalization,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: widget.labelText,
          hintText: widget.hintText,
          helperText: widget.helperText,
          border: const OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Abbrechen'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
