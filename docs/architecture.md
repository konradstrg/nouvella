# Architektur – WidgetSketch (`nouvella`)

## Überblick

WidgetSketch folgt einem **Zero-Knowledge-Relay-Modell**: Das Backend (Supabase) fungiert ausschließlich als authentifizierter, ephemeral arbeitender Briefkasten für verschlüsselte Envelopes und öffentliche Schlüsselbündel. Alle zeichen-, entschlüsselungs- und widgetrelevanten Vorgänge finden vollständig auf dem Endgerät statt.

```mermaid
flowchart LR
  subgraph Sender["Sender-Gerät (Flutter)"]
    Canvas["Canvas (CustomPainter)\nStroke-JSON / PNG"]
    E2EESend["CipherService\nAES-256-GCM (Kreis-Schlüssel)"]
    AdapterSend["BackendAdapter\n(SupabaseBackendAdapter)"]
    Canvas --> E2EESend --> AdapterSend
  end

  subgraph Relay["Self-Hostbares Supabase-Backend"]
    DB["Postgres + strikte RLS\n(devices, circles, circle_invites,\nencrypted_messages)"]
    Storage["Privater Bucket\nencrypted-blobs\n(<circle_id>/<msg_id>.bin)"]
    PushFn["Edge Function\npush-notify\n(content-free APNs/FCM)"]
    CronFn["Edge Function\ncleanup-expired\n(TTL-Löschung)"]
    DB --> PushFn
    CronFn --> DB
    CronFn --> Storage
  end

  subgraph Receiver["Empfänger-Gerät (Flutter + Native)"]
    AdapterRecv["RelaySyncService"]
    E2EERecv["CipherService\n(Keychain/Keystore Private Key)"]
    LocalStore["LocalWidgetStore\n(TTL-Pruning)"]
    Bridge["home_widget Bridge"]
    NativeWidget["iOS WidgetKit (App Group)\nAndroid Glance / AppWidget"]
    AdapterRecv --> E2EERecv --> LocalStore --> Bridge --> NativeWidget
  end

  AdapterSend -->|"Ciphertext + Nonce + TTL"| DB
  AdapterSend -->|"Optional: Encrypted Blob"| Storage
  PushFn -.->|"Silent Wakeup (kein Klartext)"| AdapterRecv
  DB -->|"Encrypted Envelopes"| AdapterRecv
```

## Schichten im Flutter-Client (`client/lib/`)

1. **`core/config/` (`ServerConfig` & `ServerConfigStore`):**
   - Verwaltet Standard- und benutzerdefinierte Self-Hosting-Instanzen (`serverUrl`, `anonKey`).
   - Erzwingt HTTPS für Remote-Instanzen; erlaubt HTTP ausschließlich für `localhost`, `127.0.0.1` und `10.0.2.2`.
2. **`core/storage/` (`SecureStorage`):**
   - Abstrahiert `flutter_secure_storage` (iOS Keychain / Android Keystore) für private E2EE-Schlüssel sowie `InMemorySecureStorage` für Tests.
3. **`features/e2ee/` (`CircleKeyStore`, `CipherService`, `EncryptedEnvelope`):**
   - Leichtgewichtiges Kreis-Schlüssel-E2EE: Ein zufälliger 256-Bit-AES-GCM-Schlüssel pro Kreis, gespeichert in `SecureStorage` und ausschließlich out-of-band über Einladungs-Tokens (`CODE#<key>`) geteilt.
   - Ein einziges Envelope pro Nachricht (`v3`) mit AAD-Bindung an `circleId`, `senderDeviceId` und `storagePath` sowie optionalem verschlüsseltem Blob-Offload.
4. **`features/canvas/`:**
   - Normalisierte Vektor-Striche (`0.0..1.0`), `CustomPainter`, Undo/Clear, Kurznachricht sowie `CanvasExporter` (Stroke-JSON + gerendertes PNG für den lokalen Encryption-Pipeline-Test und Widget-Snapshot).
5. **`features/widgets_sync/`:**
   - **`BackendAdapter`:** Entkoppelt das Backend (`SupabaseBackendAdapter` mit isoliertem `SupabaseClient` für Laufzeit-Serverwechsel; `InMemoryBackendAdapter` für Demo/Tests).
   - **`RelaySyncService`:** Lädt Envelopes, entschlüsselt lokal, speichert im `LocalWidgetStore`, bereinigt abgelaufene TTLs und stößt die `HomeWidgetBridge` an.
   - **`HomeWidgetBridge`:** Übergibt lokal entschlüsselte Vorschaudaten per `home_widget` an iOS WidgetKit (App Group) und Android AppWidget/Glance.
6. **`features/supporter/`:**
   - `SupporterBillingService` (Interface + Mock/Stub) für freiwillige Unterstützung. Bewusst **ohne** Abhängigkeiten aus Kern-Features, damit niemals Feature-Gates entstehen.

## Supabase-Backend (`supabase/`)

- **Schema (`20260101000000_init_schema.sql`):** Minimale Tabellen, TTL-Obergrenze (max. 30 Tage), privater Storage-Bucket `encrypted-blobs` (`public = false`).
- **RLS (`20260101000001_rls_policies.sql`):** `SECURITY DEFINER`-Hilfsfunktionen (`is_circle_member`, `is_circle_owner`, `owns_device`, `shares_circle_with`) mit `SET search_path = ''` verhindern RLS-Rekursionen und sichern Tabellen sowie Storage-Pfade (`<circle_id>/<message_id>.bin`).
- **Edge Functions:**
  - `push-notify`: Prüft JWT, Geräteeigentum und Kreismitgliedschaft, ermittelt Zielgeräte serverseitig und sendet inhaltsfreie Wakeup-Pushes (APNs/FCM-Stubs mit klaren TODOs).
  - `cleanup-expired`: Entfernt abgelaufene Nachrichten + Storage-Blobs per Secret-geschütztem Cron-Aufruf.
