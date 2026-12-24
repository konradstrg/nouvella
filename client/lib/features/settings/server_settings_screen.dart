import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/features/settings/server_config_form.dart';
import 'package:nouvella/features/supporter/supporter_screen.dart';
import 'package:nouvella/shared/widgets/section_card.dart';

class ServerSettingsScreen extends StatelessWidget {
  const ServerSettingsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final config = controller.serverConfig;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SectionCard(
              title: 'Server-Verbindung',
              subtitle: config == null
                  ? 'Offline-Vorschau aktiv (kein Server konfiguriert)'
                  : 'Verbunden mit ${config.normalizedUrl}',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ServerConfigForm(
                    controller: controller,
                    saveLabel: 'Speichern',
                    saveIcon: Icons.save,
                    urlHintText:
                        'https://dein-projekt.supabase.co oder http://10.0.2.2:54321',
                    onSaved: () {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Supabase-Instanz gespeichert und verbunden.',
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Icon(
                        Icons.lock_outline,
                        size: 16,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Alle Skizzen und Nachrichten sind Ende-zu-Ende-verschlüsselt.',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            SectionCard(
              title: 'Open Source & Unterstützung',
              subtitle: '100 % kostenfrei',
              child: FilledButton.tonalIcon(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => SupporterScreen(
                        billingService: controller.supporterBillingService,
                      ),
                    ),
                  );
                },
                icon: const Icon(Icons.favorite_outline),
                label: const Text('Projekt-Info & freiwillige Unterstützung'),
              ),
            ),
          ],
        );
      },
    );
  }
}
