import 'package:material_ui/material_ui.dart';
import 'package:nouvella/app/app_controller.dart';
import 'package:nouvella/features/settings/server_config_form.dart';
import 'package:nouvella/shared/widgets/section_card.dart';

/// Self-Hosting-First onboarding screen shown when no Supabase instance is
/// configured yet.
class ServerSetupScreen extends StatelessWidget {
  const ServerSetupScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Nouvella einrichten')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SectionCard(
            title: 'Mit deinem Server verbinden',
            subtitle: 'Verbinde dich mit deiner eigenen Supabase-Instanz',
            child: ServerConfigForm(
              controller: controller,
              saveLabel: 'Verbinden & Speichern',
              saveIcon: Icons.link,
              keyHintText: 'sb_publishable_... oder eyJ...',
            ),
          ),
        ],
      ),
    );
  }
}
