# Self-Hosting Guide – Nouvella

Nouvella ist zu 100 % selbst hostbar. Das komplette Relay-Backend liegt unter [`supabase/`](supabase/) und lässt sich mit der Supabase CLI (lokal via Docker oder gegen ein eigenes Supabase-Projekt) betreiben.

## Voraussetzungen

- **Docker** (für lokalen Betrieb)
- **Supabase CLI** (`supabase --version`)
- **Flutter SDK** (für den Client unter `client/`)
- Optional für Push-Benachrichtigungen: APNs `.p8`-Key (iOS) und/oder FCM v1 Service Account (Android)

## 1. Supabase lokal starten

Im Root-Verzeichnis des Repositories:

```bash
supabase start
```

Die CLI gibt am Ende **API URL** (`http://127.0.0.1:54321`) und **Publishable / Anon Key** aus.

> **Android-Emulator:** `127.0.0.1` des Host-Rechners ist dort über `http://10.0.2.2:54321` erreichbar. `ServerConfig` erlaubt HTTP ausschließlich für `localhost`, `127.0.0.1` und `10.0.2.2`; für alle Remote-Hosts ist HTTPS Pflicht.

## 2. Migrationen & RLS anwenden

Lokal:

```bash
supabase db reset
```

Für ein laufendes Remote-/Self-Hosted-Projekt:

```bash
supabase db push
```

Erstellt werden die Tabellen `devices`, `circles`, `circle_members`, `circle_invites`, `encrypted_messages`, der private Storage-Bucket `encrypted-blobs` (`public = false`, max. 2 MiB) sowie alle RLS-Policies.

## 3. Secrets & Edge Functions (optional)

Für lokale Tests lege eine nicht eingecheckte Datei `supabase/.env.local` an:

```env
CLEANUP_CRON_SECRET=replace-with-strong-random-secret

# Optional: iOS APNs
APNS_TEAM_ID=YOUR_APPLE_TEAM_ID
APNS_KEY_ID=YOUR_APNS_KEY_ID
APNS_BUNDLE_ID=de.konradstrg.nouvella
APNS_PRIVATE_KEY_P8="-----BEGIN PRIVATE KEY-----\n...\n-----END PRIVATE KEY-----"
APNS_USE_SANDBOX=true

# Optional: Android FCM v1
FCM_PROJECT_ID=your-firebase-project-id
FCM_SERVICE_ACCOUNT_JSON='{"type":"service_account",...}'
```

Für eine gehostete Instanz per CLI setzen und deployen:

```bash
supabase secrets set \
  CLEANUP_CRON_SECRET="replace-with-strong-random-secret" \
  APNS_BUNDLE_ID="de.konradstrg.nouvella"

supabase functions deploy push-notify
supabase functions deploy cleanup-expired --no-verify-jwt
```

### TTL-Cleanup per Cron

`cleanup-expired` löscht abgelaufene Nachrichten, unreferenzierte Blobs und abgelaufene Einladungen (Vorlage für `pg_cron` siehe [`supabase/cron_cleanup_example.sql`](supabase/cron_cleanup_example.sql)):

```bash
curl -X POST "https://<deine-supabase-domain>/functions/v1/cleanup-expired" \
  -H "x-cron-secret: <CLEANUP_CRON_SECRET>"
```

## 4. App verbinden

### Direkt in der App

1. App starten (`cd client && flutter run`).
2. Beim ersten Start (oder später im Tab **Einstellungen**) **Supabase Project API URL** und **Publishable / Anon Key** eingeben.
3. **Verbindung testen** und anschließend speichern.

### Standard-Instanz beim Build vorbelegen (optional)

```bash
cd client
flutter run \
  --dart-define=NOUVELLA_SUPABASE_URL=https://supabase.deine-domain.de \
  --dart-define=NOUVELLA_SUPABASE_ANON_KEY=dein-publishable-anon-key
```

## Checkliste für den Produktivbetrieb

- **HTTPS erzwingen** (z. B. via Caddy, Traefik oder Nginx vor Supabase).
- **Anonyme Anmeldungen aktivieren** (`enable_anonymous_sign_ins = true`) und Rate-Limits am Reverse-Proxy setzen.
- **Privaten Storage prüfen:** `encrypted-blobs` muss immer `public = false` bleiben.
- **Regelmäßiges TTL-Cleanup** einrichten, damit abgelaufene Ciphertexte zeitnah gelöscht werden.
