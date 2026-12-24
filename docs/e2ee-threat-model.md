# E2EE-Modell – Nouvella

Nouvella verwendet eine pragmatische Ende-zu-Ende-Verschlüsselung (**ein gemeinsamer AES-256-GCM-Schlüssel pro Kreis**), optimiert für einfache, alltagstaugliche Home-Widgets im Freundes- und Familienkreis.

## Funktionsweise

1. **Kreis-Schlüssel (`CircleKeyStore`):** Beim Erstellen eines Kreises erzeugt die App lokal einen zufälligen 256-Bit-Schlüssel und speichert ihn im Geräte-Keystore (`iOS Keychain` / `Android Keystore`). Der Server sieht diesen Schlüssel nie.
2. **Einladungs-Token (`CODE#<key>`):** Auf dem Server landet nur der SHA-256-Hash von `CODE`. Der kopierbare Einladungscode hängt `#<key>` (Base64Url) lokal an und wird out-of-band geteilt.
3. **Envelope v3:** Jede Skizze oder Botschaft wird mit AES-256-GCM (zufällige 12-Byte-Nonce, AAD über `circle_id`, `sender_device_id`, `storage_path`) als ein einzelnes Envelope verschlüsselt.
4. **Große Anhänge (`encrypted-blobs`):** Payloads > 48 KiB werden mit einem zufälligen Einmal-AES-256-GCM-Schlüssel im privaten Bucket `encrypted-blobs` gespeichert; der Blob-Schlüssel liegt ausschließlich im verschlüsselten Envelope.
5. **Ephemeralität:** Envelopes haben eine verpflichtende TTL (Standard: 7 Tage, Maximum: 30 Tage), Kreisnamen bleiben lokal (`CircleNameStore`), und `cleanup-expired` entfernt abgelaufene Daten regelmäßig.

## Was geschützt ist

- **Keine Klartext-Inhalte auf dem Server:** Weder Datenbank-Dumps noch Supabase-Admins oder Push-Provider sehen Zeichnungen oder Botschaften im Klartext.
- **Integrität & Authentizität (AEAD):** Manipulationen an Ciphertext, Nonce oder Metadaten schlagen über die AES-GCM-AAD-Prüfung fehl.
- **Saubere Kreistrennung via RLS:** Nur Mitglieder eines Kreises können dessen Envelopes und Storage-Blobs abrufen.
- **Alltagstauglichkeit:** Kein manuelles Geräte-Schlüsselmanagement und kein mehrfaches Verschlüsseln pro Empfänger-Gerät.

## Bewusste Grenzen

| Bereich | Grenze | Einordnung |
|---|---|---|
| **Kein Schutz gegen bösartigen Server / MITM** | Keine Ed25519-Gerätesignaturen oder TOFU-Fingerprint-Prüfungen. | Fokus auf Einfachheit; Self-Hosting gibt volle Serverkontrolle. |
| **Keine Forward Secrecy** | Der Kreis-Schlüssel bleibt über die Lebensdauer des Kreises statisch. | Beim Ausschluss eines Mitglieds einfach einen neuen Kreis erstellen. |
| **Metadaten** | Der Server sieht `circle_id`, Mitgliedschaften, Zeitpunkte und Ciphertext-Größen. | Kreisnamen bleiben rein lokal. |
| **Home-Screen-Widget** | Lokal entschlüsselte Skizzen sind auf dem entsperrten Home-Screen sichtbar. | Kurze TTLs, lokales Pruning und PNG-Löschung bei `clearWidget()`. |
| **Kein Cloud-Key-Backup** | Bei Geräteverlust wird ein neuer Einladungs-Token für den Kreis benötigt. | Bewusster Trade-off für ephemeres Widget-Messaging. |
