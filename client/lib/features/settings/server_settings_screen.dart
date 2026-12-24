import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/features/settings/server_config_form.dart';
import 'package:nouvella/features/supporter/supporter_screen.dart';
import 'package:nouvella/shared/widgets/section_card.dart';

class ServerSettingsScreen extends StatefulWidget {
  const ServerSettingsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<ServerSettingsScreen> createState() => _ServerSettingsScreenState();
}

class _ServerSettingsScreenState extends State<ServerSettingsScreen> {
  String? _externalFeedback;

  Future<void> _copyConnectionLink() async {
    final config = widget.controller.serverConfig;
    if (config == null) return;
    await Clipboard.setData(ClipboardData(text: config.toConnectionUri()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Verbindungslink kopiert (für zweites Gerät einfügbar).'),
      ),
    );
  }

  Future<void> _disconnect() async {
    final hasBundledDefault = ServerConfig.bundledDefault() != null;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          hasBundledDefault
              ? 'Standard-Server wiederherstellen?'
              : 'Server-Verbindung trennen?',
        ),
        content: const Text(
          'Die gespeicherte Server-Verbindung wird entfernt.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Abbrechen'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(hasBundledDefault ? 'Zurücksetzen' : 'Trennen'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await widget.controller.disconnectServer();
    if (!mounted) return;
    setState(() => _externalFeedback = 'Server-Verbindung getrennt.');
  }

  @override
  Widget build(BuildContext context) {
    final hasBundledDefault = ServerConfig.bundledDefault() != null;

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final config = widget.controller.serverConfig;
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
                    controller: widget.controller,
                    saveLabel: 'Speichern',
                    saveIcon: Icons.save,
                    urlHintText:
                        'https://dein-projekt.supabase.co oder http://10.0.2.2:54321',
                    externalFeedback: _externalFeedback,
                    onSaved: () {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Supabase-Instanz gespeichert und verbunden.',
                          ),
                        ),
                      );
                    },
                    extraActions: [
                      if (config != null)
                        OutlinedButton.icon(
                          onPressed: _copyConnectionLink,
                          icon: const Icon(Icons.share),
                          label: const Text('Link kopieren'),
                        ),
                      TextButton(
                        onPressed: widget.controller.isBusy ? null : _disconnect,
                        child: Text(
                          hasBundledDefault
                              ? 'Standard wiederherstellen'
                              : 'Verbindung trennen',
                        ),
                      ),
                    ],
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
                        billingService:
                            widget.controller.supporterBillingService,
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
