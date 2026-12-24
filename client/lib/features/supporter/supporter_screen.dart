import 'package:material_ui/material_ui.dart';
import 'package:nouvella/features/supporter/supporter_billing_service.dart';
import 'package:nouvella/shared/widgets/section_card.dart';

class SupporterScreen extends StatefulWidget {
  const SupporterScreen({
    super.key,
    required this.billingService,
  });

  final SupporterBillingService billingService;

  @override
  State<SupporterScreen> createState() => _SupporterScreenState();
}

class _SupporterScreenState extends State<SupporterScreen> {
  SupporterStatus? _status;
  List<SupporterTier> _tiers = const <SupporterTier>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final status = await widget.billingService.getStatus();
      final tiers = await widget.billingService.listAvailableTiers();
      if (!mounted) return;
      setState(() {
        _status = status;
        _tiers = tiers;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Supporter-Status konnte nicht geladen werden: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _selectTier(SupporterTier tier) async {
    setState(() => _loading = true);
    try {
      final updated = await widget.billingService.purchaseVoluntarySupport(tier);
      if (!mounted) return;
      setState(() => _status = updated);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Vielen Dank! Test-Status aktualisiert: ${tier.title}'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unterstützung fehlgeschlagen: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _restore() async {
    setState(() => _loading = true);
    try {
      final restored = await widget.billingService.restorePurchases();
      if (!mounted) return;
      setState(() => _status = restored);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Supporter-Status geprüft.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Wiederherstellung fehlgeschlagen: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Projekt unterstützen (freiwillig)')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                SectionCard(
                  title: '100 % Open Source – keine Paywalls',
                  subtitle: 'Freiwillige Unterstützung ohne Feature-Locks',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'E2EE-Verschlüsselung, Kreise (Paare, Familie, Freunde), '
                        'Zeichnen und Self-Hosting stehen allen dauerhaft kostenlos offen. '
                        'Ein Supporter-Abo schaltet keine gesperrten Kernfunktionen frei, '
                        'sondern hilft beim Betrieb der öffentlichen Relay-Instanz, '
                        'Store-Gebühren und unabhängigen Sicherheits-Audits.',
                        style: theme.textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 12),
                      Chip(
                        avatar: Icon(
                          _status?.isSupporting == true
                              ? Icons.favorite
                              : Icons.lock_open,
                          size: 18,
                        ),
                        label: Text(_status?.activeTier.title ?? 'Kein Abo aktiv'),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Provider: ${_status?.providerLabel ?? '-'}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                for (final tier in _tiers)
                  SectionCard(
                    title: tier.title,
                    subtitle: tier.priceLabel,
                    trailing: FilledButton.tonal(
                      onPressed: () => _selectTier(tier),
                      child: const Text('Unterstützen'),
                    ),
                    child: Text(tier.description),
                  ),
                OutlinedButton.icon(
                  onPressed: _restore,
                  icon: const Icon(Icons.restore),
                  label: const Text('Käufe wiederherstellen'),
                ),
              ],
            ),
    );
  }
}
