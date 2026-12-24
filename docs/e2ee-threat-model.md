# E2EE Threat Model – WidgetSketch (`nouvella`)

> **Status:** Gehärtetes v2-Protokoll (Basis für ein künftiges unabhängiges Sicherheits-Audit).

## Sicherheitsziele

1. **Vertraulichkeit von Inhalten:** Weder der Betreiber einer Supabase-Instanz noch Push-Provider (Apple APNs / Google FCM) können Zeichnungen, Bilder oder Kurznachrichten lesen.
2. **Authentizität & Integrität (v2):** Jedes `key_bundle` trägt einen per **Ed25519-Identitätsschlüssel signierten X25519-Prekey** (`signed_prekey_sig`). Jedes v2-Envelope ist zusätzlich per **Ed25519 Encrypt-then-Sign** über vollständige Metadaten (`circle_id`, `sender_device_id`, `recipient_device_id`, `storage_path`), Ephemeral Key, Nonce, Ciphertext und GCM-Tag signiert.
3. **TOFU & Key-Change-Erkennung:** Der Client pinnt die Ed25519-Identitätsschlüssel aller Kontaktgeräte lokal (`PeerTrustStore`) und blockiert stilles Senden/Empfangen bei unerwarteten Schlüsseländerungen, bis der Nutzer den neuen Fingerprint manuell prüft und bestätigt.
4. **Datensparsamkeit & Ephemeralität:** Envelopes haben eine verpflichtende TTL (Standard: 7 Tage, DB-Maximum: 30 Tage), Kreisnamen bleiben rein lokal (`CircleNameStore`), und große Anhänge werden symmetrisch AES-256-GCM-verschlüsselt im privaten Bucket `encrypted-blobs` (`<circle_id>/<message_id>.bin`) ausgelagert.

---

## Was E2EE abdeckt ✅

- **Zeichnungsdaten (Stroke-JSON & PNG-Exports):** Verlassen das Sender-Gerät ausschließlich als AEAD-verschlüsselter Ciphertext (inline oder als verschlüsselter Storage-Blob).
- **Kurznachrichten / Captions:** Werden zusammen mit den Zeichen-Daten im selben verschlüsselten Payload gekapselt.
- **Absender-Authentifizierung (v2):** Selbst ein kompromittierter Relay-Server kann kein gültiges v2-Envelope unter fremder `sender_device_id` fälschen, einen fremden X25519-Prekey ohne gültige Ed25519-Signatur unterschieben oder auf unsignierte v1-Envelopes downgraden (`allowLegacyV1 = false`, verpflichtende Prekey-Signatur- und Known-Sender-Prüfung).
- **Unerwartete Schlüsselwechsel (TOFU):** Ändert sich der Ed25519-Identitätsschlüssel eines bekannten Geräts (Neuinstallation oder MITM-Angriff), schlägt der Client sichtbar Alarm und verlangt eine manuelle Bestätigung nach Fingerprint-Vergleich.
- **Private Schlüssel:** Werden lokal im Plattform-Keystore (`iOS Keychain` / `Android Keystore`) erzeugt und gespeichert; bei Prekey-Rotation bleibt der langfristige Ed25519-Identitätsschlüssel stabil.
- **Storage-Blobs (`encrypted-blobs`):** Größere Payloads (> 48 KiB) werden mit einem zufälligen 256-Bit-AES-GCM-Key + AAD (`blob|v2|<circle_id>|<storage_path>`) verschlüsselt; der Blob-Key selbst liegt ausschließlich im E2EE-Envelope, und `storage_path` muss exakt mit dem signierten äußeren Envelope und dem Zielkreis übereinstimmen (`upsert: false`).

---

## Was E2EE **NICHT** abdeckt ❌ (und wie wir damit umgehen)

| Bereich | Risiko / Grenze | Gegenmaßnahmen |
|---|---|---|
| **Metadaten (Traffic-Analyse)** | Der Server sieht, *wer* (User-/Device-UUID) Mitglied in welchem `circle_id` ist, *wann* Nachrichten gesendet werden und wie groß Ciphertexte sind. | Minimales Schema (Kreisnamen lokal in `CircleNameStore`), Self-Hosting-First-Betrieb für volle Datenhoheit, optionales Payload-Padding als künftige Erweiterung. |
| **Push-Benachrichtigungen (APNs / FCM)** | Apple und Google sehen Push-Tokens, Zeitpunkte und Häufigkeit von Zustellungen (sofern Push aktiviert wird). | Self-Hosting funktioniert per Realtime + Widget-Refresh komplett **ohne** FCM/APNs; bei aktiviertem Push sind Payloads streng inhaltsfrei. |
| **Rate-Limits & Denial of Service** | Ein kompromittierter Client oder anonymer Account könnte den Relay mit vielen Envelopes oder Registrierungen fluten. | Reverse-Proxy-Rate-Limits, DB-Constraints (TTL max. 30 Tage, Blob max. 2 MiB, Invite-Max-Uses). |
| **Schlüssel-Verlust, Backup & Multi-Device** | Geht ein Gerät verloren, sind lokale Schlüssel unwiederbringlich weg; neue Geräte können vergangene Envelopes nicht entschlüsseln. | Bewusster Trade-off (ephemeres Widget-Messaging statt Cloud-Archiv). |
| **Kompromittiertes Endgerät / Home-Screen-Widget** | Ein entsperrtes Gerät (oder ein sichtbares Home-Screen-Widget) legt lokal entschlüsselte Skizzen gegenüber Personen mit physischem Blick/Zugriff offen. | Home-Screen-Widgets sind per Natur sichtbar; kurze TTLs und lokales Pruning reduzieren die Exposition. |
| **Erster Schlüsselaustausch ohne Verifikation (TOFU)** | Beim allerersten Kontakt (bevor der Fingerprint verglichen wurde) gilt Trust-On-First-Use. | Einladungsdialog zeigt den eigenen Ed25519-Fingerprint direkt an, damit Kontakte ihn out-of-band abgleichen können. |

---

## Verbleibendes Audit-Backlog (vor formellem Sicherheits-Siegel)

1. **Post-Compromise Forward Secrecy (Ratcheting):** Wird der aktuelle X25519-Prekey des Empfängers gestohlen, können zuvor mitgeschnittene v2-Envelopes bis zur nächsten Prekey-Rotation entschlüsselt werden. Manuelle Prekey-Rotation ist bereits implementiert; für maximale Forward Secrecy perspektivisch Übergang zu **Double Ratchet** / **MLS (RFC 9420)**.
2. **Pure-Dart-Speicherverwaltung (`package:cryptography`):** Dart-GC garantiert kein sicheres Überschreiben (Zeroization) von Schlüssel-Bytes im RAM. Für ein formelles Audit Evaluierung von `flutter_rust_bridge` + `libsodium` / `openmls`.
3. **Prekey-Rotation & Key-Scoping:** Manuelle Prekey-Rotation ist implementiert, überschreibt aber aktuell den vorherigen X25519-Prekey sofort (geplant: Grace-Period für In-Flight-Nachrichten sowie Key-Scoping pro Server/User).
4. **Unabhängiges externes Audit:** Kryptografie, Supabase-RLS-Policies (inkl. `device_in_circle`-Helper in `20260101000004_security_hardening.sql`), Edge Functions und Invite-RPCs müssen vor produktivem Vertrauen unabhängig geprüft werden.
