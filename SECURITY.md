# Security Policy – WidgetSketch (`nouvella`)

## Aktueller Sicherheitsstatus: Prototyp (Audit ausstehend)

> **WICHTIG:** Dieses Repository stellt ein **frühes, mit KI-Unterstützung erstelltes Open-Source-Grundgerüst** dar.
> Es hat **noch kein unabhängiges Kryptografie- oder Sicherheits-Audit** durchlaufen.
>
> **Empfehlung:** Verwende diesen Code aktuell **nicht** für hochsensible Kommunikation, bevor eine manuelle Komplettprüfung sowie ein externes Audit abgeschlossen sind.

## Transparenz zu KI-Unterstützung

Teile des initialen Codes (u. a. E2EE-Schnittstellen, X25519/AES-GCM-Prototyp, Supabase-Schema, RLS-Policies und Edge-Function-Stubs) wurden KI-gestützt generiert. Daraus ergeben sich konkrete Prüfpflichten vor einem produktiven Release:

1. **Manuelles Code-Review** aller kryptografischen Abläufe, Fehlerpfade und Storage-Zugriffe.
2. **Lizenz- und Urheberrechtsprüfung** aller eingebundenen Abhängigkeiten (`client/pubspec.yaml`, Deno-Imports).
3. **Unabhängiges Sicherheits-Audit** für folgende Kernbereiche:
   - **E2EE-Schicht (`client/lib/features/e2ee/`):** Protokolldesign (Übergang von statischem ECIES-Prototyp zu authentifiziertem X3DH/Double-Ratchet oder MLS, Schlüsselrotation, Gruppen-Key-Distribution, Evaluierung von `flutter_rust_bridge` + `libsodium` zwecks Speicher-Zeroization).
   - **Supabase RLS (`supabase/migrations/20260101000001_rls_policies.sql`):** Verifikation gegen Privilegieneskalation, Cross-Circle-Leaks, Storage-Pfad-Manipulation und `SECURITY DEFINER`-Härtung.
   - **Authentifizierung & Geräteregistrierung:** Missbrauchsschutz bei anonymer Anmeldung, Rate-Limiting, Einladungs-Token-Validierung.
   - **Native Widget-Grenzen:** Schutz lokal entschlüsselter Vorschaubilder in iOS App Groups / Android SharedPreferences und Keychain-Accessibility-Flags.

## Schwachstellen melden (Responsible Disclosure)

Falls du eine Sicherheitslücke in der E2EE-Implementierung, den RLS-Policies, Edge Functions oder im Client findest:

1. **Eröffne bitte kein öffentliches Issue** für noch ungepatchte Sicherheitslücken.
2. Kontaktiere die Maintainer privat über den im Repository hinterlegten Sicherheitskontakt (bzw. Private Security Advisory der genutzten Git-Plattform).
3. Gib nach Möglichkeit an:
   - betroffene Datei(en) / Commit-Hash,
   - Reproduktionsschritte oder Proof-of-Concept,
   - Einschätzung der Auswirkung (Vertraulichkeit, Integrität, Metadaten-Leak, RLS-Bypass).

## Weiterführende Dokumente

- Vollständiges Bedrohungsmodell: [docs/e2ee-threat-model.md](docs/e2ee-threat-model.md)
- Architekturübersicht: [docs/architecture.md](docs/architecture.md)
