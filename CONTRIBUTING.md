# Contributing zu WidgetSketch (`nouvella`)

Vielen Dank für dein Interesse am Projekt! Beiträge zu Code, Kryptografie-Reviews, Plattform-Widgets, Übersetzungen und Dokumentation sind herzlich willkommen.

## Projekt-Grundwerte (nicht verhandelbar)

1. **Keine Feature-Paywalls:** Pull Requests, die Kernfunktionen (E2EE, Kreise, Zeichnen, Self-Hosting, Widget-Sync) hinter Bezahl- oder Abo-Abfragen sperren, werden abgelehnt.
2. **E2EE-by-Design:** Keine Klartext-Inhalte, unverschlüsselte Vorschauen oder private Schlüssel dürfen jemals an Backend-Tabellen, Logs, Crash-Reports oder Push-Payloads gesendet werden.
3. **Self-Hosting First:** Jede Backend-Änderung muss als reproduzierbare Migration unter `supabase/migrations/` vorliegen.

## Richtlinien für KI-unterstützte Beiträge

Da das initiale Grundgerüst dieses Repositories mit KI-Unterstützung erstellt wurde, gelten für alle zukünftigen Commits und Pull Requests strenge Transparenz- und Qualitätsregeln:

1. **Offenlegungspflicht:** Wenn Code, SQL-Migrationen oder Dokumentation maßgeblich mit Hilfe eines LLM/KI-Tools erstellt wurden, vermerke dies klar in der PR-Beschreibung (und idealerweise per Commit-Trailer, z. B. `Assisted-by: <Tool/Modell>`).
2. **Vollständiges Verständnis & manuelle Prüfung:** Einreichende Personen übernehmen die volle Verantwortung für jede eingereichte Zeile. KI-Output darf **niemals** ungeprüft eingereicht werden.
3. **Lizenz- & Urheberrechts-Check:** Vergewissere dich, dass keine fremden urheberrechtlich geschützten Codeblöcke mit inkompatibler Lizenz übernommen wurden.
4. **Erhöhte Hürde bei sicherheitskritischem Code:** Änderungen an `client/lib/features/e2ee/`, `client/lib/core/storage/`, `supabase/migrations/*rls*` und Auth-Flows erfordern:
   - vollständige Unit-/Integrationstests (inkl. Negativ-/Manipulations-Tests),
   - explizite Aktualisierung von `docs/e2ee-threat-model.md`,
   - ein dokumentiertes manuelles Security-Review durch mindestens eine weitere Person vor einem Release.

## Hinweis zur Wahl der Hosting-Plattform (z. B. Codeberg vs. GitHub / Forgejo)

Wenn du dieses Repository öffentlich hostest oder forkst, prüfe vorab die **aktuellen Nutzungsbedingungen und KI-Richtlinien der jeweiligen Plattform**:

- **Codeberg:** Codeberg hat (bzw. diskutiert und pflegt) strenge Richtlinien in seinen Terms of Use / Community-Standards rund um KI-generierten Code („AI slop“, Urheberrechtsklarheit, menschliche Verantwortung und Transparenz). Da das Grundgerüst hier KI-unterstützt entstanden ist, prüfe vor dem öffentlichen Betrieb auf Codeberg unbedingt die aktuell gültigen Codeberg-Regeln, dokumentiere die menschliche Prüfung/Überarbeitung transparent und beachte eventuelle Beschränkungen für KI-generierte Inhalte.
- **GitHub / GitLab / eigenes Forgejo:** Bieten derzeit tolerantere Richtlinien gegenüber KI-unterstütztem Open-Source-Code, solange Lizenz- und Urheberrechtsanforderungen eingehalten werden. Für vollständige Unabhängigkeit kann das Repo jederzeit auf einer selbst gehosteten Forgejo-/Gitea-Instanz betrieben werden.

## Entwicklungs-Workflow

```bash
cd client
flutter pub get
flutter analyze
flutter test
```

Bitte stelle sicher, dass `flutter analyze` ohne Warnungen durchläuft und alle Tests unter `client/test/` grün sind.
