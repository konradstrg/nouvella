import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/features/settings/server_config_form.dart';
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

  String? _importFeedback;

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
        _importFeedback =
            'Verbindungslink übernommen – jetzt testen oder verbinden.';
      });
    } on ServerConfigValidationException catch (e) {
      setState(() => _importFeedback = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('WidgetSketch einrichten')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SectionCard(
            title: 'Mit deiner Supabase-Instanz verbinden',
            subtitle:
                '100 % Self-Hosting-First – deine Daten bleiben auf deinem Server',
            child: ServerConfigForm(
              controller: widget.controller,
              urlController: _urlController,
              anonKeyController: _keyController,
              saveLabel: 'Verbinden & Speichern',
              saveIcon: Icons.link,
              keyHintText: 'sb_publishable_... oder eyJ...',
              externalFeedback: _importFeedback,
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
          ListenableBuilder(
            listenable: widget.controller,
            builder: (context, _) => Center(
              child: TextButton.icon(
                onPressed: widget.controller.isBusy
                    ? null
                    : () => widget.controller.startOfflinePreview(),
                icon: const Icon(Icons.offline_bolt_outlined),
                label: const Text('Ohne Server testen (Offline-Vorschau)'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
