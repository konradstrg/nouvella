# Nouvella

Open-Source, Ende-zu-Ende-verschlüsselte Flutter-App, um Zeichnungen und kurze Botschaften direkt auf die Home-Screen-Widgets von Freund\*innen, Familie und Partner\*innen zu schicken – ohne Paywalls und zu 100 % selbst hostbar.

## Features

- **Zeichnen & Botschaften:** Schlichte Zeichenfläche mit 16 Farben, Strichstärke, Radiergummi, Rückgängig/Wiederholen und optionaler Nachricht.
- **Home-Screen-Widgets:** Automatische Hintergrund-Synchronisation für Android (AppWidget) & iOS (WidgetKit-Vorlage), inkl. automatischem Darkmode.
- **Kreise & Einladungen:** Private Gruppen mit lokalen Namen und kurzlebigen Einladungs-Codes.
- **Ende-zu-Ende-verschlüsselt:** AES-256-GCM mit lokalem Kreis-Schlüssel – der Server sieht weder Skizzen noch Nachrichten im Klartext.
- **Self-Hosting First:** Komplettes Supabase-Backend (Schema, RLS, Storage, Edge Functions) direkt im Repository unter [`supabase/`](supabase/).

## Schnellstart

```bash
cd client
flutter pub get
flutter run
```

Beim ersten Start gibst du deine Supabase **Project API URL** und deinen **Publishable / Anon Key** ein. Wie du dein eigenes Backend aufsetzt, steht im [Self-Hosting Guide](SELF_HOSTING.md).

## Struktur

- [`client/`](client/) – Flutter-App (Android, iOS, Web)
- [`supabase/`](supabase/) – Datenbank-Migrationen, RLS-Policies & Edge Functions
- [`docs/`](docs/) – Architektur & E2EE-Modell

## Dokumentation

- [Self-Hosting Guide](SELF_HOSTING.md)
- [Architektur](docs/architecture.md)
- [E2EE-Modell](docs/e2ee-threat-model.md)
- [Security Policy](SECURITY.md)
- [Contributing](CONTRIBUTING.md)

## Lizenz

Veröffentlicht unter der **Mozilla Public License 2.0 (MPL-2.0)** – siehe [LICENSE](LICENSE).
