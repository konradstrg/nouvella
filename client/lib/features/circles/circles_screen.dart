import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/utils/format_helpers.dart';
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
      final fingerprint = controller.publicKeyBundle?.shortFingerprint ?? '-';
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Einladungscode (24 h gültig)'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Teile diesen Code sicher (z. B. persönlich oder per Messenger). '
                'Auf dem Server liegt nur der SHA-256-Hash:',
              ),
              const SizedBox(height: 12),
              SelectableText(
                invite.code,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
              ),
              const SizedBox(height: 12),
              Text(
                'Dein Public-Key-Fingerprint zum Abgleich:\n$fingerprint',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
              ),
            ],
          ),
          actions: [
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: invite.code));
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Einladungscode kopiert.')),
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
    final rawCode = await showDialog<String>(
      context: context,
      builder: (_) => const _TextInputDialog(
        title: 'Kreis per Code beitreten',
        labelText: 'Einladungscode',
        hintText: 'ABCD-EFGH-JKLM',
        confirmLabel: 'Beitreten',
        textCapitalization: TextCapitalization.characters,
      ),
    );

    if (rawCode == null || rawCode.isEmpty) return;
    try {
      await controller.joinCircleByInvite(rawCode);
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

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final circles = controller.circles;
        final bundle = controller.publicKeyBundle;
        final selectedCircle = controller.selectedCircle;
        final keyChangeAlerts = controller.keyChangeAlerts;

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (keyChangeAlerts.isNotEmpty)
              SectionCard(
                title: 'Sicherheitswarnung: Schlüssel geändert',
                subtitle:
                    'Bitte vergleiche den Fingerprint persönlich mit deinem Kontakt (Neuinstallation oder MITM).',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final alert in keyChangeAlerts) ...[
                      Text(
                        'Gerät: ${shortId(alert.bundle.deviceId)}',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      Text(
                        'Alt: ${alert.previousFingerprint ?? '-'}',
                        style: const TextStyle(fontFamily: 'monospace'),
                      ),
                      Text(
                        'Neu: ${alert.currentFingerprint}',
                        style: const TextStyle(fontFamily: 'monospace'),
                      ),
                      const SizedBox(height: 6),
                      FilledButton.tonalIcon(
                        onPressed: controller.isBusy
                            ? null
                            : () => controller.acceptPeerKeyChange(alert.bundle),
                        icon: const Icon(Icons.verified_user),
                        label: const Text('Neuen Schlüssel akzeptieren'),
                      ),
                      const Divider(),
                    ],
                  ],
                ),
              ),
            SectionCard(
              title: 'Mein Gerät (E2EE-Identität)',
              subtitle:
                  'Ed25519-Identität + signierter X25519-Prekey (nur öffentliche Schlüssel werden geteilt)',
              trailing: OutlinedButton.icon(
                onPressed: controller.isBusy
                    ? null
                    : () async {
                        try {
                          final updated = await controller.rotateLocalPreKey();
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'Prekey rotiert (jetzt v${updated.keyVersion}, Identität unverändert).',
                              ),
                            ),
                          );
                        } catch (e) {
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Rotation fehlgeschlagen: $e')),
                          );
                        }
                      },
                icon: const Icon(Icons.key),
                label: const Text('Prekey rotieren'),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText('Device-ID: ${controller.device?.id ?? '-'}'),
                  const SizedBox(height: 4),
                  SelectableText(
                    'Ed25519-Fingerprint: ${bundle?.shortFingerprint ?? '-'}',
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Prekey-Version: v${bundle?.keyVersion ?? 1} • Signiert: ${bundle?.signedPreKeySignatureBase64 != null ? 'ja' : 'nein'}',
                  ),
                ],
              ),
            ),
            SectionCard(
              title: 'Kreise (Paare, Familie, Freunde)',
              subtitle: 'Unbegrenzt & 100 % Self-Hosted',
              trailing: FilledButton.tonalIcon(
                onPressed: () => _showCreateCircleDialog(context),
                icon: const Icon(Icons.add),
                label: const Text('Neu'),
              ),
              child: circles.isEmpty
                  ? const Text(
                      'Noch keine Kreise vorhanden. Erstelle einen neuen Kreis oder tritt per Code bei.',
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
                            onTap: () => controller.selectCircle(circle.id),
                          ),
                      ],
                    ),
            ),
            SectionCard(
              title: 'Einladungen',
              subtitle: selectedCircle == null
                  ? 'Wähle einen Kreis oder tritt per Code bei'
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
                    label: const Text('Per Code beitreten'),
                  ),
                ],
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
    this.hintText,
    this.helperText,
    this.textCapitalization = TextCapitalization.sentences,
  });

  final String title;
  final String labelText;
  final String confirmLabel;
  final String? hintText;
  final String? helperText;
  final TextCapitalization textCapitalization;

  @override
  State<_TextInputDialog> createState() => _TextInputDialogState();
}

class _TextInputDialogState extends State<_TextInputDialog> {
  final TextEditingController _controller = TextEditingController();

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
