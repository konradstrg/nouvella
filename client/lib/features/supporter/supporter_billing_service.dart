/// Voluntary supporter tiers.
///
/// CORE PRINCIPLE (NO FEATURE-TIERING):
/// Supporting the project NEVER unlocks gated features. E2EE, circles, drawing,
/// and self-hosting remain 100% open to everyone regardless of supporter status.
/// Supporter contributions strictly fund community hosting, Apple/Google store
/// fees, and independent security audits.
enum SupporterTier {
  none(
    id: 'none',
    title: 'Kein Abo aktiv',
    priceLabel: '0 €',
    description: 'Alle App-Funktionen sind dauerhaft und vollständig verfügbar.',
  ),
  coffeeMonthly(
    id: 'supporter_coffee_monthly',
    title: 'Community Supporter',
    priceLabel: '2,99 € / Monat (Beispiel)',
    description: 'Hilft beim Betrieb der öffentlichen Relay-Instanz und Store-Gebühren.',
  ),
  hostingSupporter(
    id: 'supporter_hosting_yearly',
    title: 'Audit & Hosting Supporter',
    priceLabel: '24,99 € / Jahr (Beispiel)',
    description: 'Unterstützt Open-Source-Entwicklung und unabhängige Sicherheits-Audits.',
  );

  const SupporterTier({
    required this.id,
    required this.title,
    required this.priceLabel,
    required this.description,
  });

  final String id;
  final String title;
  final String priceLabel;
  final String description;
}

class SupporterStatus {
  const SupporterStatus({
    required this.activeTier,
    this.renewsAt,
    required this.providerLabel,
  });

  final SupporterTier activeTier;
  final DateTime? renewsAt;
  final String providerLabel;

  bool get isSupporting => activeTier != SupporterTier.none;
}

/// Store / billing abstraction (e.g. RevenueCat, StoreKit 2, Google Play Billing,
/// or external open-source donations for F-Droid/self-hosted builds).
///
/// IMPORTANT: Keep this service strictly decoupled from core features so no
/// paywall checks ever creep into E2EE, circles, canvas, or sync code.
abstract class SupporterBillingService {
  Future<SupporterStatus> getStatus();
  Future<List<SupporterTier>> listAvailableTiers();
  Future<SupporterStatus> purchaseVoluntarySupport(SupporterTier tier);
  Future<SupporterStatus> restorePurchases();
}

/// Mock/stub implementation for development and FOSS builds without proprietary
/// store SDKs.
///
/// TODO(billing): Wire an optional `RevenueCatSupporterBillingService` or native
/// StoreKit/Play Billing adapter behind a build flavor so F-Droid / FOSS builds
/// stay 100% free of proprietary blobs.
class MockSupporterBillingService implements SupporterBillingService {
  SupporterTier _activeTier = SupporterTier.none;

  @override
  Future<SupporterStatus> getStatus() async {
    return SupporterStatus(
      activeTier: _activeTier,
      renewsAt: _activeTier == SupporterTier.none
          ? null
          : DateTime.now().toUtc().add(const Duration(days: 30)),
      providerLabel: 'Mock / Stub (noch nicht mit StoreKit/RevenueCat verbunden)',
    );
  }

  @override
  Future<List<SupporterTier>> listAvailableTiers() async {
    return const <SupporterTier>[
      SupporterTier.coffeeMonthly,
      SupporterTier.hostingSupporter,
    ];
  }

  @override
  Future<SupporterStatus> purchaseVoluntarySupport(SupporterTier tier) async {
    _activeTier = tier;
    return getStatus();
  }

  @override
  Future<SupporterStatus> restorePurchases() async => getStatus();
}
