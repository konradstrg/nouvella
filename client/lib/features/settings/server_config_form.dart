import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/core/config/server_config.dart';

/// Shared form for entering, validating, testing, and saving a Supabase
/// self-hosting server URL and publishable/anon key.
class ServerConfigForm extends StatefulWidget {
  const ServerConfigForm({
    super.key,
    required this.controller,
    required this.saveLabel,
    required this.saveIcon,
    this.urlController,
    this.anonKeyController,
    this.urlHintText = 'https://dein-projekt.supabase.co',
    this.keyHintText,
    this.externalFeedback,
    this.onSaved,
    this.extraActions = const <Widget>[],
  });

  final AppController controller;
  final String saveLabel;
  final IconData saveIcon;
  final TextEditingController? urlController;
  final TextEditingController? anonKeyController;
  final String urlHintText;
  final String? keyHintText;
  final String? externalFeedback;
  final VoidCallback? onSaved;
  final List<Widget> extraActions;

  @override
  State<ServerConfigForm> createState() => _ServerConfigFormState();
}

class _ServerConfigFormState extends State<ServerConfigForm> {
  late final TextEditingController _urlController;
  late final TextEditingController _keyController;
  late final bool _ownsUrlController;
  late final bool _ownsKeyController;

  bool _testing = false;
  String? _feedback;
  ServerConfig? _lastAppliedConfig;

  @override
  void initState() {
    super.initState();
    _ownsUrlController = widget.urlController == null;
    _ownsKeyController = widget.anonKeyController == null;
    _lastAppliedConfig = widget.controller.serverConfig;

    _urlController = widget.urlController ??
        TextEditingController(
          text: widget.controller.serverConfig?.serverUrl ?? '',
        );
    _keyController = widget.anonKeyController ??
        TextEditingController(
          text: widget.controller.serverConfig?.anonKey ?? '',
        );
    widget.controller.addListener(_syncFromControllerConfig);
  }

  void _syncFromControllerConfig() {
    final current = widget.controller.serverConfig;
    if (current == _lastAppliedConfig) return;
    _lastAppliedConfig = current;
    if (_ownsUrlController) {
      _urlController.text = current?.serverUrl ?? '';
    }
    if (_ownsKeyController) {
      _keyController.text = current?.anonKey ?? '';
    }
  }

  @override
  void didUpdateWidget(covariant ServerConfigForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.externalFeedback != null &&
        widget.externalFeedback != oldWidget.externalFeedback) {
      _feedback = widget.externalFeedback;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncFromControllerConfig);
    if (_ownsUrlController) _urlController.dispose();
    if (_ownsKeyController) _keyController.dispose();
    super.dispose();
  }

  Future<void> _testConnection() async {
    final validationError = ServerConfig.validate(
      serverUrl: _urlController.text,
      anonKey: _keyController.text,
    );
    if (validationError != null) {
      setState(() => _feedback = validationError);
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

  Future<void> _save() async {
    try {
      final config = ServerConfig.custom(
        serverUrl: _urlController.text,
        anonKey: _keyController.text,
      );
      await widget.controller.saveCustomServerConfig(config);
      if (!mounted) return;
      widget.onSaved?.call();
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
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _urlController,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: 'Supabase Project API URL',
                hintText: widget.urlHintText,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _keyController,
              decoration: InputDecoration(
                labelText: 'Supabase Publishable / Anon Key',
                hintText: widget.keyHintText,
                border: const OutlineInputBorder(),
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
                  onPressed: widget.controller.isBusy ? null : _save,
                  icon: Icon(widget.saveIcon),
                  label: Text(widget.saveLabel),
                ),
                ...widget.extraActions,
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
        );
      },
    );
  }
}
