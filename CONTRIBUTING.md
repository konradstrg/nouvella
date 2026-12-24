# Contributing zu Nouvella

Beiträge zu Code, Kryptografie-Reviews, Plattform-Widgets, Übersetzungen und Dokumentation sind jederzeit willkommen.

## Grundprinzipien

1. **Keine Feature-Paywalls:** Kernfunktionen (E2EE, Kreise, Zeichnen, Self-Hosting, Widget-Sync) bleiben für alle frei zugänglich.
2. **E2EE-by-Design:** Keine Klartext-Inhalte, unverschlüsselten Vorschauen oder geheimen Schlüssel dürfen jemals an Backend-Tabellen, Logs, Crash-Reports oder Push-Payloads gesendet werden.
3. **Self-Hosting First:** Jede Datenbank- oder Backend-Änderung muss als reproduzierbare Migration unter `supabase/migrations/` vorliegen.

## Hinweise für Pull Requests

- Halte Änderungen möglichst klein, klar abgegrenzt und nachvollziehbar.
- Änderungen an sicherheitskritischem Code (`client/lib/features/e2ee/`, `client/lib/core/storage/`, `supabase/migrations/*rls*` und Auth-Flows) sollten immer passende Unit-/Integrationstests (inkl. Negativtests) und bei Bedarf eine Aktualisierung von [docs/e2ee-threat-model.md](docs/e2ee-threat-model.md) enthalten.
- Achte darauf, dass neu eingebundene Abhängigkeiten mit der **MPL-2.0**-Lizenz kompatibel sind.

## Entwicklungs-Workflow

```bash
cd client
flutter pub get
flutter analyze
flutter test
```

Bitte stelle sicher, dass `flutter analyze` ohne Warnungen durchläuft und alle Tests unter `client/test/` grün sind.
