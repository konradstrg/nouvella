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
    await controller.createCircle(createdName);
  }

  @override
  Widget build(BuildContext context) {
    final circles = controller.circles;
    final bundle = controller.publicKeyBundle;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SectionCard(
          title: 'Mein Gerät (E2EE-Identität)',
          subtitle: 'Nur der öffentliche Schlüssel wird mit Kreis-Mitgliedern geteilt',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Device-ID: ${controller.device?.id ?? '-'}'),
              const SizedBox(height: 4),
              Text(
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
          subtitle: 'Unbegrenzt & ohne Paywall',
          trailing: FilledButton.tonalIcon(
            onPressed: () => _showCreateCircleDialog(context),
            icon: const Icon(Icons.add),
            label: const Text('Neu'),
          ),
          child: circles.isEmpty
              ? const Text('Noch keine Kreise vorhanden. Erstelle deinen ersten Kreis.')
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
        const SectionCard(
          title: 'Einladungen (Ausbau-Stub)',
          subtitle: 'Sichere Out-of-Band-Verifikation geplant',
          child: Text(
            'Geplanter Ablauf: Kurzlebiger Einladungs-QR-Code inkl. Public-Key-Fingerprint, '
            'damit neue Mitglieder direkt verifiziert (TOFU + Safety-Number-Check) beitreten können.',
          ),
        ),
      ],
    );
  }
}
