# Architektur – Nouvella

Nouvella folgt einem **Zero-Knowledge-Relay-Modell**: Das Supabase-Backend fungiert ausschließlich als authentifizierter, ephemerer Briefkasten für verschlüsselte Envelopes und minimale Routing-Metadaten. Zeichnen, Ver-/Entschlüsselung und Widget-Rendering laufen vollständig auf dem Endgerät.

```mermaid
flowchart LR
  subgraph Sender["Sender-Gerät (Flutter)"]
    Canvas["Canvas\nStroke-JSON / PNG"]
    E2EESend["CipherService\nAES-256-GCM (Kreis-Schlüssel)"]
    AdapterSend["SupabaseBackendAdapter"]
    Canvas --> E2EESend --> AdapterSend
  end

  subgraph Relay["Supabase-Backend (Self-Hostbar)"]
    DB["Postgres + RLS\n(devices, circles, circle_invites,\nencrypted_messages)"]
    Storage["Privater Bucket\nencrypted-blobs"]
    PushFn["push-notify\n(content-free)"]
    CronFn["cleanup-expired\n(TTL-Löschung)"]
    DB --> PushFn
    CronFn --> DB
    CronFn --> Storage
  end

  subgraph Receiver["Empfänger-Gerät (Flutter + Native)"]
    AdapterRecv["RelaySyncService"]
    E2EERecv["CipherService\n(Kreis-Schlüssel aus Keychain/Keystore)"]
    LocalStore["LocalWidgetStore\n(TTL-Pruning)"]
    Bridge["HomeWidgetBridge"]
    NativeWidget["Android AppWidget\niOS WidgetKit"]
    AdapterRecv --> E2EERecv --> LocalStore --> Bridge --> NativeWidget
  end

  AdapterSend -->|"Ciphertext + Nonce + TTL"| DB
  AdapterSend -->|"Optional: Encrypted Blob"| Storage
  PushFn -.->|"Silent Wakeup"| AdapterRecv
  DB -->|"Encrypted Envelopes"| AdapterRecv
```

## Flutter-Client (`client/lib/`)

- **`app/` (`AppController`, `CirclesController`, `InboxSyncController`, `SessionRuntime`):** Verbindungslebenszyklus, Kreis-Verwaltung, Realtime-Abos und gemeinsamer Runtime-Aufbau für Vordergrund- und Hintergrund-Sync.
- **`core/` (`ServerConfig`, `SecureStorage`):** Validierung/Persistenz der Supabase-Verbindung (HTTPS-Pflicht für Remote-Hosts) und Keychain-/Keystore-Abstraktion.
- **`features/e2ee/` (`CircleKeyStore`, `CipherService`, `EncryptedEnvelope`):** Ein 256-Bit-AES-GCM-Schlüssel pro Kreis, gespeichert im Geräte-Keystore und out-of-band per Einladungs-Token (`CODE#<key>`) geteilt. Ein Envelope (`v3`) pro Nachricht mit AAD-Bindung und optionalem Blob-Offload ab 48 KiB.
- **`features/canvas/`:** Normalisierte Vektor-Striche (`0.0..1.0`), 16 Farben, Radiergummi, Undo/Redo und PNG-Export (512×512) für native Widgets.
- **`features/widgets_sync/`:** `SupabaseBackendAdapter` (isolierter Client pro Server-Konfiguration), `RelaySyncService` (inkrementeller Sync, TTL-Pruning) und `HomeWidgetBridge` (`home_widget`).

## Supabase-Backend (`supabase/`)

- **Schema & RLS (`supabase/migrations/`):** Minimale Tabellen, TTL-Limit (max. 30 Tage), privater Storage-Bucket `encrypted-blobs` (`<circle_id>/<message_id>.bin`) und `SECURITY DEFINER`-Hilfsfunktionen gegen RLS-Rekursionen.
- **Edge Functions (`supabase/functions/`):** `push-notify` (inhaltsfreie Wakeup-Pushes nach JWT-/Mitgliedschaftsprüfung) und `cleanup-expired` (Secret-geschützte TTL-Bereinigung).
