# WidgetSketch (Arbeitstitel / Repo-Paket: `nouvella`)

Eine **100 % Open-Source**, Ende-zu-Ende-verschlüsselte (E2EE) Flutter-App, mit der Freunde, Familien und Paare Zeichnungen und Kurznachrichten direkt auf die Home-Screen-Widgets anderer Geräte senden können – ohne Feature-Paywalls und vollständig selbst hostbar.

> **Wichtiger Hinweis zu KI-Unterstützung & Sicherheitsstatus**
>
> Das Grundgerüst dieses Repositories (Architektur, Flutter-Scaffold, Supabase-Migrationen, RLS-Policies, Edge-Function-Stubs und Dokumentation) wurde **mit KI-Unterstützung erstellt**.
> - Sämtlicher Code muss vor produktivem Einsatz **manuell geprüft**, auf **Lizenz- und Urheberrechtskonformität** kontrolliert und getestet werden.
> - Sicherheitskritische Komponenten (**E2EE-Kryptografie, Schlüsselverwaltung, Supabase-RLS-Policies und Auth-Flows**) sind ein **Prototyp** und benötigen vor realem Vertrauensanspruch ein **unabhängiges Sicherheits-Audit**.
> - Weitere Details stehen in [SECURITY.md](SECURITY.md), [CONTRIBUTING.md](CONTRIBUTING.md) und [docs/e2ee-threat-model.md](docs/e2ee-threat-model.md).

## Leitprinzipien

- **Kein Feature-Tiering / keine Paywall für Kernfunktionen:** E2EE, Kreise (Paare, Familie, Freunde), Zeichnen und Self-Hosting stehen allen uneingeschränkt offen. Ein optionales Supporter-Abo dient ausschließlich der freiwilligen Finanzierung von Community-Hosting, Store-Gebühren und Audits.
- **E2EE-by-Design:** Der Relay-Server speichert ausschließlich Ciphertexte, Nonces/IVs, TTL-Zeitstempel, öffentliche Schlüsselbündel und minimale Routing-Metadaten. Klartext-Zeichnungen/Notizen und Private Keys verlassen niemals das Gerät.
- **100 % Self-Hostbar:** Das komplette Supabase-Backend (Schema, RLS, privater Storage-Bucket, Edge Functions) liegt direkt in [`supabase/`](supabase/) und lässt sich reproduzierbar per Supabase CLI / Docker starten. In der App lässt sich jederzeit eine eigene `serverUrl` + `anonKey` eintragen.

## Repository-Struktur

```text
.
├── README.md
├── CONTRIBUTING.md
├── SECURITY.md
├── SELF_HOSTING.md
├── client/                     # Flutter-App (iOS + Android, Paketname: nouvella)
│   ├── pubspec.yaml
│   ├── lib/
│   │   ├── main.dart
│   │   ├── app/                # App-Shell & State-Controller
│   │   ├── core/               # ServerConfig (Default/Custom) & SecureStorage
│   │   ├── features/
│   │   │   ├── auth/           # Anonym/Pseudonym + Device-Registrierung
│   │   │   ├── circles/        # Paare, Familie, Freunde
│   │   │   ├── canvas/         # CustomPainter Stroke-Engine + JSON/PNG-Export
│   │   │   ├── e2ee/           # KeyManager, CipherService (X25519 + HKDF + AES-GCM)
│   │   │   ├── widgets_sync/   # BackendAdapter, SupabaseAdapter, RelaySync, home_widget
│   │   │   ├── settings/       # Custom Server URL / Anon Key testen & speichern
│   │   │   └── supporter/      # Freiwilliges Supporter-Abo (ohne Feature-Gate)
│   │   └── shared/
│   ├── test/                   # Unit- & Widget-Tests
│   ├── ios/Runner/             # WidgetKit & App-Group-Gerüst + Guide
│   └── android/app/src/main/   # AppWidget/Glance-Gerüst + Guide
├── supabase/                   # Self-hostbares Backend (auf gleicher Ebene wie client/)
│   ├── config.toml
│   ├── seed.sql
│   ├── migrations/
│   └── functions/              # push-notify & cleanup-expired (Deno/TypeScript)
└── docs/
    ├── architecture.md
    └── e2ee-threat-model.md
```

## Schnellstart

### 1. Flutter Client starten (lokaler Demo-Modus ohne Server)

```bash
cd client
flutter pub get
flutter test
flutter run
```

Ohne eigene Server-URL startet die App im lokalen Demo-Modus (`InMemoryBackendAdapter`), sodass du Zeichenfläche, E2EE-Selbsttest, Kreise und Widget-Vorschau direkt ausprobieren kannst.

### 2. Eigenes Supabase-Backend lokal starten

Eine vollständige Schritt-für-Schritt-Anleitung (inkl. Migrationen, APNs/FCM-Secrets und Custom-URL-Anbindung in der App) findest du in [SELF_HOSTING.md](SELF_HOSTING.md).

## Weiterführende Dokumentation

- [docs/architecture.md](docs/architecture.md) – Systemarchitektur, Datenflüsse & Widget-Bridge
- [docs/e2ee-threat-model.md](docs/e2ee-threat-model.md) – Bedrohungsmodell: Was E2EE schützt und was **nicht**
- [SELF_HOSTING.md](SELF_HOSTING.md) – Eigenbetrieb mit Supabase CLI / Docker
- [SECURITY.md](SECURITY.md) – Sicherheitsstatus, Audit-Checkliste & Schwachstellenmeldung
- [CONTRIBUTING.md](CONTRIBUTING.md) – Mitwirken, KI-Richtlinien & Hosting-Plattform-Hinweise
