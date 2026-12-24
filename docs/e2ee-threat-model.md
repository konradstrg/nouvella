# E2EE-Modell – WidgetSketch (`nouvella`)

> **Ansatz:** Pragmatische, leichtgewichtige Ende-zu-Ende-Verschlüsselung (**1 gemeinsamer AES-256-GCM-Schlüssel pro Kreis**) – optimiert für eine kleine, alltagstaugliche Home-Widget-App für Freunde, Paare und Familien ohne kompliziertes Key-Management.

## Wie es funktioniert

1. **Ein AES-256-GCM-Schlüssel pro Kreis (`CircleKeyStore`):** Beim Erstellen eines Kreises erzeugt die App lokal einen zufälligen 256-Bit-Schlüssel und speichert ihn im Plattform-Keystore (`iOS Keychain` / `Android Keystore`). Der Server sieht diesen Schlüssel niemals.
2. **Einladungs-Token (`CODE#<key>`):** Beim Erstellen einer Einladung wird auf dem Server nur der SHA-256-Hash von `CODE` gespeichert. Der kopierbare Einladungs-Token enthält lokal `#<key>` (Base64Url), den du per Messenger oder persönlich teilst. Beim Beitreten löst der Empfänger `CODE` beim Server ein und speichert `<key>` lokal.
3. **1 Envelope pro Nachricht (Version 3):** Jede Zeichnung oder Kurznachricht wird mit dem Kreis-Schlüssel (AES-256-GCM, zufällige 12-Byte-Nonce, AAD über `circle_id`, `sender_device_id`, `storage_path`) verschlüsselt und als **ein einziges** Envelope in `encrypted_messages` abgelegt.
4. **Große Anhänge (`encrypted-blobs`):** Payloads > 48 KiB werden mit einem zufälligen Einmal-AES-256-GCM-Schlüssel im privaten Bucket `encrypted-blobs` (`<circle_id>/<msg_id>.bin`) gespeichert; der Blob-Schlüssel liegt ausschließlich im verschlüsselten Envelope.
5. **Ephemeralität & Datensparsamkeit:** Envelopes haben eine verpflichtende TTL (Standard: 7 Tage, DB-Maximum: 30 Tage), Kreisnamen bleiben rein lokal (`CircleNameStore`), und `cleanup-expired` räumt abgelaufene Nachrichten, unreferenzierte Blobs und abgelaufene Einladungen regelmäßig auf.

---

## Was geschützt ist ✅

- **Keine Klartext-Skizzen oder -Notizen auf dem Server:** Weder Datenbank-Dumps noch Supabase-Admins oder Push-Provider sehen Zeichnungen oder Captions im Klartext.
- **Integrität & Authentizität der Payloads (AEAD):** Manipulationen an Ciphertext, Nonce, `circle_id`, `sender_device_id` oder `storage_path` schlagen über AES-GCM-AAD fehl.
- **Saubere Kreistrennung via RLS:** Nur Mitglieder eines Kreises können dessen Envelopes und Storage-Blobs abrufen.
- **Unkomplizierter Alltag:** Kein TOFU-Blockieren bei Handywechsel, keine Key-Bundles, kein N-faches Verschlüsseln pro Gerät.

---

## Bewusste Grenzen (Trade-offs) ❌

| Bereich | Bewusste Grenze | Einordnung |
|---|---|---|
| **Kein Schutz gegen bösartigen Server / MITM** | Es gibt bewusst keine Ed25519-Gerätesignaturen oder TOFU-Fingerprint-Prüfungen. | Für kleine Widget-Kritzeleien überwiegen Einfachheit und störungsfreie UX. |
| **Keine Forward Secrecy / Post-Compromise Security** | Der Kreis-Schlüssel ist statisch für die Lebensdauer des Kreises. Wer den Kreis verlässt, hatte den Schlüssel zuvor. | Bei Ausschluss eines Mitglieds einfach einen neuen Kreis erstellen. |
| **Metadaten** | Der Server sieht `circle_id`, Mitgliedschaften, Zeitpunkte und Ciphertext-Größen. | Kreisnamen bleiben lokal; Self-Hosting gibt volle Datenhoheit. |
| **Home-Screen-Widget** | Lokal entschlüsselte Skizzen sind auf dem entsperrten Home-Screen sichtbar. | Kurze TTLs + lokales Pruning + PNG-Löschung in `clearWidget()`. |
| **Kein Cloud-Key-Backup** | Geht das Gerät verloren, braucht man einen neuen Einladungs-Token für den Kreis. | Bewusst einfacher Trade-off für ephemeres Widget-Messaging. |
