# Security Policy – Nouvella

## Sicherheitsstatus

Nouvella setzt auf Ende-zu-Ende-Verschlüsselung (AES-256-GCM pro Kreis) und strikte Supabase-RLS-Policies, hat aber bisher **kein unabhängiges externes Sicherheits-Audit** durchlaufen. Für hochsensible Kommunikation sollte dies berücksichtigt werden.

## Sicherheitskritische Bereiche

Besondere Sorgfalt und Reviews gelten insbesondere für:

- **E2EE-Schicht (`client/lib/features/e2ee/`):** Kreis-Schlüssel-Erzeugung, AES-256-GCM-Verschlüsselung, AAD-Bindung und Out-of-Band-Weitergabe über Einladungs-Tokens (`CODE#<key>`).
- **Supabase RLS (`supabase/migrations/`):** Absicherung gegen Cross-Circle-Zugriffe, Storage-Pfad-Manipulation und Privilegieneskalation.
- **Auth & Einladungen:** Missbrauchsschutz bei anonymer Anmeldung, Rate-Limiting und Einladungs-Token-Validierung.
- **Native Widgets:** Schutz lokal entschlüsselter Vorschaubilder in iOS App Groups / Android SharedPreferences sowie Keychain-/Keystore-Zugriffsregeln.

## Schwachstellen melden

Wenn du eine Sicherheitslücke findest:

1. **Bitte kein öffentliches Issue** für noch ungepatchte Schwachstellen eröffnen.
2. Kontaktiere die Maintainer privat über den Sicherheitskontakt des Repositories.
3. Hilfreich sind betroffene Datei(en), Reproduktionsschritte und eine kurze Einschätzung der Auswirkung.

## Weiterführend

- [E2EE-Modell & bewusste Grenzen](docs/e2ee-threat-model.md)
- [Architekturübersicht](docs/architecture.md)
