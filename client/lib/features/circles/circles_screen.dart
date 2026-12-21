import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/shared/widgets/section_card.dart';

class CirclesScreen extends StatelessWidget {
  const CirclesScreen({super.key, required this.controller});

  final AppController controller;

  Future<void> _showCreateCircleDialog(BuildContext context) async {
    final nameController = TextEditingController();
    final createdName = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Neuen Kreis erstellen'),
        content: TextField(
          controller: nameController,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Lokaler Name (z. B. Familie, Partner:in, WG)',
            helperText: 'Wird lokal gehalten – der Server sieht nur eine UUID.',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Abbrechen'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(nameController.text.trim()),
            child: const Text('Erstellen'),
          ),
        ],
      ),
    );
    nameController.dispose();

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
    final codeController = TextEditingController();
    final rawCode = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Kreis per Code beitreten'),
        content: TextField(
          controller: codeController,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(
            labelText: 'Einladungscode',
            hintText: 'ABCD-EFGH-JKLM',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Abbrechen'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(codeController.text.trim()),
            child: const Text('Beitreten'),
          ),
        ],
      ),
    );
    codeController.dispose();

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
    final circles = controller.circles;
    final bundle = controller.publicKeyBundle;
    final selectedCircle = controller.selectedCircle;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SectionCard(
          title: 'Mein Gerät (E2EE-Identität)',
          subtitle:
              'Nur der öffentliche Schlüssel wird mit Kreis-Mitgliedern geteilt',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText('Device-ID: ${controller.device?.id ?? '-'}'),
              const SizedBox(height: 4),
              SelectableText(
                'Public-Key-Fingerprint: ${bundle?.shortFingerprint ?? '-'}',
                style: const TextStyle(fontFamily: 'monospace'),
              ),
              const SizedBox(height: 4),
              Text('Key-Version: v${bundle?.keyVersion ?? 1}'),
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
                          '${circle.members.length} Mitglied(er) • ID: ${circle.id.substring(0, 8)}…',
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
  }
}
