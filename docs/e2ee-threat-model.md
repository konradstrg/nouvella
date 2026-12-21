# E2EE Threat Model – WidgetSketch (`nouvella`)

> **Status:** Prototyp-Bedrohungsmodell (Basis für ein künftiges unabhängiges Sicherheits-Audit).

## Sicherheitsziele

1. **Vertraulichkeit von Inhalten:** Weder der Betreiber der öffentlichen Relay-Instanz noch ein selbst gehosteter Supabase-Server, noch Push-Provider (Apple APNs / Google FCM) können Zeichnungen, Bilder oder Kurznachrichten lesen.
2. **Integrität & Kontextbindung:** Manipulierte Ciphertexte, Nonces oder umgeleitete Metadaten (`circle_id`, `sender_device_id`, `recipient_device_id`, `envelope_version`) werden durch AEAD-Authentifizierung (AAD) erkannt und verworfen.
3. **Datensparsamkeit & Ephemeralität:** Envelopes haben eine verpflichtende TTL (Standard: 7 Tage, DB-Maximum: 30 Tage) und werden server- wie clientseitig bereinigt.

---

## Was E2EE abdeckt ✅

- **Zeichnungsdaten (Stroke-JSON & PNG-Exports):** Verlassen das Sender-Gerät ausschließlich als AEAD-verschlüsselter Ciphertext.
- **Kurznachrichten / Captions:** Werden zusammen mit den Zeichen-Daten im selben verschlüsselten Payload gekapselt.
- **Private Schlüssel:** Werden lokal im Plattform-Keystore (`iOS Keychain` / `Android Keystore`) erzeugt und gespeichert; nur öffentliche Schlüssel (`key_bundles`) werden hochgeladen.
- **Storage-Blobs (`encrypted-blobs`):** Größere Anhänge liegen ausschließlich verschlüsselt im privaten Bucket (`public = false`) unter `<circle_id>/<message_id>.bin`.
- **Verfälschung auf dem Transportweg / durch den Server:** Ein bösartiger Server kann keinen gültigen Ciphertext unbemerkt verändern oder aus einem anderen Kreis einschleusen (gebunden über AEAD-AAD).

---

## Was E2EE **NICHT** abdeckt ❌ (und wie wir damit umgehen)

| Bereich | Risiko / Grenze | Geplante Gegenmaßnahmen |
|---|---|---|
| **Metadaten (Traffic-Analyse)** | Der Server sieht, *wer* (User-/Device-UUID) Mitglied in welchem `circle_id` ist, *wann* Nachrichten gesendet werden und wie groß Ciphertexte sind. | Minimales Schema (keine Klartext-Kreisnamen auf dem Server), optionales Payload-Padding gegen Größenrückschlüsse, Self-Hosting-Option für volle Datenhoheit. |
| **Push-Benachrichtigungen (APNs / FCM)** | Apple und Google sehen Push-Tokens, Zeitpunkte und Häufigkeit von Zustellungen. | **Streng inhaltsfreie Wakeup-Pushes:** Kein Klartext, keine Namen, keine Vorschauen im Push-Payload – nur `circle_id`/`message_id` (oder komplett leeres Wakeup-Signal). |
| **Rate-Limits & Denial of Service** | Ein kompromittierter Client oder anonymer Account könnte den Relay mit vielen Envelopes oder Registrierungen fluten. | Reverse-Proxy-Rate-Limits, DB-Constraints (TTL max. 30 Tage, Blob max. 2 MiB), künftig Proof-of-Work oder Invite-Gate für neue Accounts. |
| **Schlüssel-Verlust, Backup & Multi-Device** | Geht ein Gerät verloren, sind alte lokale Schlüssel und nicht-entschlüsselte Nachrichten unwiederbringlich weg. Neue Zweitgeräte können vergangene Envelopes nicht nachträglich entschlüsseln. | Bewusster Trade-off (ephemeres Widget-Messaging statt Cloud-Archiv). Für Multi-Device: explizite Geräte-Koppelung per QR-Code und Fanout an alle aktiven `key_bundles` eines Kreises. |
| **Kompromittiertes Endgerät / Lock-Screen-Widget** | Ein entsperrtes Gerät (oder ein sichtbar auf dem Home-Screen angezeigtes Widget) legt die lokal entschlüsselte Skizze gegenüber Personen mit physischem Blick/Zugriff offen. | Home-Screen-Widgets sind per Natur sichtbar. Optionale App-Einstellung für „Unscharfe Vorschau auf Sperrbildschirm“ / kurze TTLs (z. B. 24h). |
| **Aktiver MITM beim Schlüsselaustausch (Server-Key-Substitution)** | Ohne Out-of-Band-Verifikation könnte ein kompromittierter Server bei der Erstverbindung einen fremden Public Key unterschieben. | Sicherheitsnummer / `shortFingerprint`-Vergleich (QR-Code) beim Kreis-Beitritt und Warnung bei Key-Änderungen (TOFU + Key-Change-Alert). |

---

## Bekannte Einschränkungen des v1-Prototyps (Audit-Backlog)

1. **Keine kryptografische Sender-Signatur im Payload:** Der v1-Prototyp nutzt ephemeres X25519 -> Empfänger-X25519 (ECIES). Ein kompromittierter Server oder ein anderes Kreis-Mitglied mit Kenntnis des öffentlichen Empfänger-Schlüssels könnte eine Nachricht mit gefälschter `sender_device_id` konstruieren (RLS verhindert dies gegenüber normalen Clients, nicht aber gegenüber einem bösartigen Server).
   - **Ziel für Produktion:** Getrennte Ed25519-Identitätsschlüssel, X3DH/Double-Ratchet (oder **MLS / RFC 9420** für größere Kreise) inklusive authentifiziertem Absendernachweis.
2. **Kein Forward-Secrecy-Ratchet bei langfristiger Empfänger-Key-Kompromittierung:** Wird der statische X25519-Private-Key des Empfängers gestohlen, könnten zuvor mitgeschnittene v1-Envelopes entschlüsselt werden.
   - **Ziel für Produktion:** Einmal-Prekeys (OPKs) + Double Ratchet / MLS-Epochen mit regelmäßiger Schlüsselrotation.
3. **Pure-Dart-Speicherverwaltung (`package:cryptography`):** Dart-GC garantiert kein sicheres Überschreiben (Zeroization) von Schlüssel-Bytes im RAM.
   - **Ziel für Produktion:** Evaluierung nativer Bindings via `flutter_rust_bridge` + `libsodium` / `ring`.
