import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/features/supporter/supporter_screen.dart';
import 'package:nouvella/shared/widgets/section_card.dart';

class ServerSettingsScreen extends StatefulWidget {
  const ServerSettingsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<ServerSettingsScreen> createState() => _ServerSettingsScreenState();
}

class _ServerSettingsScreenState extends State<ServerSettingsScreen> {
  late final TextEditingController _urlController;
  late final TextEditingController _anonKeyController;
  String? _testFeedback;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(
      text: widget.controller.serverConfig.serverUrl,
    );
    _anonKeyController = TextEditingController(
      text: widget.controller.serverConfig.anonKey,
    );
  }

  @override
  void dispose() {
    _urlController.dispose();
    _anonKeyController.dispose();
    super.dispose();
  }

  Future<void> _testConnection() async {
    final validationError = ServerConfig.validate(
      serverUrl: _urlController.text,
      anonKey: _anonKeyController.text,
    );
    if (validationError != null) {
      setState(() => _testFeedback = 'Ungültige Eingabe: $validationError');
      return;
    }

    setState(() {
      _testing = true;
      _testFeedback = null;
    });

    try {
      final candidate = ServerConfig.custom(
        serverUrl: _urlController.text,
        anonKey: _anonKeyController.text,
      );
      final result = await widget.controller.testServerConfig(candidate);
      if (!mounted) return;
      setState(() {
        final latency =
            result.latencyMs != null ? ' (${result.latencyMs} ms)' : '';
        _testFeedback = '${result.message}$latency';
      });
    } finally {
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  Future<void> _saveCustomConfig() async {
    try {
      final config = ServerConfig.custom(
        serverUrl: _urlController.text,
        anonKey: _anonKeyController.text,
      );
      await widget.controller.saveCustomServerConfig(config);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Eigene Supabase-Instanz gespeichert.')),
      );
    } on ServerConfigValidationException catch (e) {
      if (!mounted) return;
      setState(() => _testFeedback = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _testFeedback = 'Speichern/Verbinden fehlgeschlagen: $e');
    }
  }

  Future<void> _resetToDefault() async {
    await widget.controller.resetServerConfigToDefault();
    if (!mounted) return;
    setState(() {
      _urlController.text = widget.controller.serverConfig.serverUrl;
      _anonKeyController.text = widget.controller.serverConfig.anonKey;
      _testFeedback = 'Auf Standard-Instanz zurückgesetzt.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final config = widget.controller.serverConfig;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SectionCard(
          title: 'Self-Hosting / Server-Konfiguration',
          subtitle: config.isCustom
              ? 'Aktuell verbunden mit benutzerdefinierter Instanz'
              : 'Standard-Konfiguration aktiv',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _urlController,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'Supabase Server URL',
                  hintText: 'https://supabase.example.org oder http://10.0.2.2:54321',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _anonKeyController,
                decoration: const InputDecoration(
                  labelText: 'Supabase Anon Key (Publishable)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _testing ? null : _testConnection,
                    icon: const Icon(Icons.network_check),
                    label: Text(_testing ? 'Prüfe…' : 'Verbindung testen'),
                  ),
                  FilledButton.icon(
                    onPressed: widget.controller.isBusy ? null : _saveCustomConfig,
                    icon: const Icon(Icons.save),
                    label: const Text('Speichern'),
                  ),
                  TextButton(
                    onPressed: widget.controller.isBusy ? null : _resetToDefault,
                    child: const Text('Standard wiederherstellen'),
                  ),
                ],
              ),
              if (_testFeedback != null) ...[
                const SizedBox(height: 10),
                SelectableText(_testFeedback!),
              ],
              if (widget.controller.statusMessage != null) ...[
                const SizedBox(height: 10),
                SelectableText(
                  'Status: ${widget.controller.statusMessage!}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
        SectionCard(
          title: 'Projekt unterstützen',
          subtitle: 'Freiwilliges Supporter-Abo ohne Feature-Gate',
          child: FilledButton.tonalIcon(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SupporterScreen(
                    billingService: widget.controller.supporterBillingService,
                  ),
                ),
              );
            },
            icon: const Icon(Icons.favorite_outline),
            label: const Text('Supporter-Optionen öffnen'),
          ),
        ),
        const SectionCard(
          title: 'Transparenz & Sicherheitsstatus',
          subtitle: 'Open-Source-Prototyp (Audit ausstehend)',
          child: Text(
            'Dieses Grundgerüst wurde mit KI-Unterstützung erstellt. '
            'E2EE-Kryptografie, Supabase-RLS-Policies und Auth-Flows benötigen '
            'vor produktivem Einsatz eine manuelle Prüfung sowie ein unabhängiges '
            'Sicherheits-Audit. Details siehe SECURITY.md und docs/e2ee-threat-model.md.',
          ),
        ),
      ],
    );
  }
}
