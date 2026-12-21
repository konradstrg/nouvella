import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/shared/widgets/section_card.dart';

/// Self-Hosting-First onboarding screen shown when no Supabase instance is
/// configured yet. Supports direct URL + Key input or pasting a shared
/// `nouvella://connect?...` connection link from another device.
class ServerSetupScreen extends StatefulWidget {
  const ServerSetupScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<ServerSetupScreen> createState() => _ServerSetupScreenState();
}

class _ServerSetupScreenState extends State<ServerSetupScreen> {
  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _keyController = TextEditingController();
  final TextEditingController _linkController = TextEditingController();

  bool _testing = false;
  String? _feedback;

  @override
  void dispose() {
    _urlController.dispose();
    _keyController.dispose();
    _linkController.dispose();
    super.dispose();
  }

  void _importConnectionLink() {
    try {
      final parsed = ServerConfig.fromConnectionUri(_linkController.text);
      setState(() {
        _urlController.text = parsed.normalizedUrl;
        _keyController.text = parsed.anonKey;
        _feedback = 'Verbindungslink übernommen – jetzt testen oder verbinden.';
      });
    } on ServerConfigValidationException catch (e) {
      setState(() => _feedback = e.message);
    }
  }

  Future<void> _testConnection() async {
    final err = ServerConfig.validate(
      serverUrl: _urlController.text,
      anonKey: _keyController.text,
    );
    if (err != null) {
      setState(() => _feedback = err);
      return;
    }

    setState(() {
      _testing = true;
      _feedback = null;
    });

    try {
      final candidate = ServerConfig.custom(
        serverUrl: _urlController.text,
        anonKey: _keyController.text,
      );
      final result = await widget.controller.testServerConfig(candidate);
      if (!mounted) return;
      final latency =
          result.latencyMs != null ? ' (${result.latencyMs} ms)' : '';
      setState(() => _feedback = '${result.message}$latency');
    } finally {
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  Future<void> _connectAndSave() async {
    try {
      final config = ServerConfig.custom(
        serverUrl: _urlController.text,
        anonKey: _keyController.text,
      );
      await widget.controller.saveCustomServerConfig(config);
    } on ServerConfigValidationException catch (e) {
      if (!mounted) return;
      setState(() => _feedback = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _feedback = 'Verbinden fehlgeschlagen: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('WidgetSketch einrichten')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SectionCard(
            title: 'Mit deiner Supabase-Instanz verbinden',
            subtitle: '100 % Self-Hosting-First – deine Daten bleiben auf deinem Server',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _urlController,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: 'Supabase Project API URL',
                    hintText: 'https://dein-projekt.supabase.co',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _keyController,
                  decoration: const InputDecoration(
                    labelText: 'Supabase Publishable / Anon Key',
                    hintText: 'sb_publishable_... oder eyJ...',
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
                      onPressed:
                          widget.controller.isBusy ? null : _connectAndSave,
                      icon: const Icon(Icons.link),
                      label: const Text('Verbinden & Speichern'),
                    ),
                  ],
                ),
                if (_feedback != null) ...[
                  const SizedBox(height: 12),
                  SelectableText(_feedback!),
                ],
                if (widget.controller.statusMessage != null) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    'Status: ${widget.controller.statusMessage!}',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
          SectionCard(
            title: 'Verbindungslink einfügen (zweites Gerät)',
            subtitle: 'Von einem bereits verbundenen Gerät kopieren',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _linkController,
                  decoration: const InputDecoration(
                    labelText: 'nouvella://connect?url=...&key=...',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _importConnectionLink,
                  icon: const Icon(Icons.download_done),
                  label: const Text('Link übernehmen'),
                ),
              ],
            ),
          ),
          Center(
            child: TextButton.icon(
              onPressed: widget.controller.isBusy
                  ? null
                  : () => widget.controller.startOfflinePreview(),
              icon: const Icon(Icons.offline_bolt_outlined),
              label: const Text('Ohne Server testen (Offline-Vorschau)'),
            ),
          ),
        ],
      ),
    );
  }
}
