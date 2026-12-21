# Self-Hosting Guide – WidgetSketch (`nouvella`)

WidgetSketch ist zu 100 % selbst hostbar. Das komplette Relay-Backend liegt unter [`supabase/`](supabase/) und lässt sich reproduzierbar mit der Supabase CLI und Docker (oder gegen eine selbst gehostete Supabase-Docker-Instanz) betreiben.

## Voraussetzungen

- **Docker** (laufender Docker-Daemon)
- **Supabase CLI** (`supabase --version`)
- **Flutter SDK** (für den Client unter `client/`)
- Optional für Push-Benachrichtigungen: Apple Developer APNs `.p8`-Key und/oder Firebase Cloud Messaging (FCM v1) Service Account

---

## Schritt 1: Supabase lokal starten

Wechsle in das **Root-Verzeichnis** des Repositories (dort, wo `client/` und `supabase/` auf derselben Ebene liegen):

```bash
supabase start
```

Die CLI startet Postgres, GoTrue (Auth), PostgREST, Storage und Edge Runtime lokal und gibt am Ende die lokalen Zugangsdaten aus:

- **API URL:** `http://127.0.0.1:54321`
- **Publishable / Anon Key:** `<local-anon-key>`
- **Studio URL:** `http://127.0.0.1:54323`

> **Hinweis für Android-Emulator:** Aus dem Android-Emulator ist `127.0.0.1` des Host-Rechners unter `http://10.0.2.2:54321` erreichbar. `ServerConfig` erlaubt HTTP explizit für `localhost`, `127.0.0.1` und `10.0.2.2` – für alle anderen Hosts wird HTTPS erzwungen.

---

## Schritt 2: Datenbank-Migrationen & RLS anwenden

Wende die Migrationen (`20260101000000_init_schema.sql` und `20260101000001_rls_policies.sql`) sauber an:

```bash
supabase db reset
```

Dadurch werden erstellt:
- Tabellen: `devices`, `circles`, `circle_members`, `key_bundles`, `encrypted_messages`
- Privater Storage-Bucket `encrypted-blobs` (`public = false`, max. 2 MiB)
- Alle strikten Row-Level-Security-(RLS)-Policies und `SECURITY DEFINER`-Hilfsfunktionen

Für ein bereits laufendes Remote-/Self-Hosted-Projekt statt `db reset`:

```bash
supabase db push
```

---

## Schritt 3: Secrets für APNs, FCM & TTL-Cleanup setzen

Lege für lokale Edge-Function-Tests eine **nicht eingecheckte** Datei `supabase/.env.local` an (durch `.gitignore` ausgeschlossen):

```env
# Gemeinsames Secret für den TTL-Cleanup-Cronjob
CLEANUP_CRON_SECRET=replace-with-strong-random-secret

# iOS APNs (optional – ohne Secrets läuft push-notify im Stub-Modus)
APNS_TEAM_ID=YOUR_APPLE_TEAM_ID
APNS_KEY_ID=YOUR_APNS_KEY_ID
APNS_BUNDLE_ID=de.konradstrg.nouvella
APNS_PRIVATE_KEY_P8="-----BEGIN PRIVATE KEY-----\n...\n-----END PRIVATE KEY-----"
APNS_USE_SANDBOX=true

# Android FCM v1 (optional – ohne Secrets läuft push-notify im Stub-Modus)
FCM_PROJECT_ID=your-firebase-project-id
FCM_SERVICE_ACCOUNT_JSON='{"type":"service_account",...}'
```

Für ein gehostetes/verlinktes Supabase-Projekt setzt du die Secrets per CLI:

```bash
supabase secrets set \
  CLEANUP_CRON_SECRET="replace-with-strong-random-secret" \
  APNS_TEAM_ID="YOUR_APPLE_TEAM_ID" \
  APNS_KEY_ID="YOUR_APNS_KEY_ID" \
  APNS_BUNDLE_ID="de.konradstrg.nouvella" \
  APNS_USE_SANDBOX="false" \
  FCM_PROJECT_ID="your-firebase-project-id"
```

---

## Schritt 4: Edge Functions lokal starten oder deployen

Lokal mit Secrets testen:

```bash
supabase functions serve --env-file supabase/.env.local
```

Auf eine eigene Supabase-Instanz deployen:

```bash
supabase functions deploy push-notify
supabase functions deploy cleanup-expired --no-verify-jwt
```

### TTL-Cleanup per Cron einrichten

Die Funktion `cleanup-expired` löscht abgelaufene Einträge aus `encrypted_messages` sowie zugehörige Blobs aus `encrypted-blobs`. Rufe sie regelmäßig (z. B. stündlich via System-Cron, Kubernetes CronJob oder direkt per `pg_cron` + `pg_net` – fertige Vorlage siehe [`supabase/cron_cleanup_example.sql`](supabase/cron_cleanup_example.sql)) auf:

```bash
curl -X POST "https://<deine-supabase-domain>/functions/v1/cleanup-expired" \
  -H "x-cron-secret: <CLEANUP_CRON_SECRET>"
```

---

## Schritt 5: Flutter-App auf deine eigene Instanz zeigen

### Option A: Direkt in der App (ohne Neubau)

1. Starte die App (`cd client && flutter run`).
2. Öffne den Tab **Server**.
3. Trage deine **Supabase Server URL** (z. B. `https://supabase.deine-domain.de` oder lokal `http://10.0.2.2:54321`) und deinen **Supabase Anon Key** ein.
4. Klicke auf **Verbindung testen** und anschließend auf **Speichern**.
5. Mit **Standard wiederherstellen** kannst du jederzeit zurückwechseln.

### Option B: Standard-Instanz beim Build festlegen

```bash
cd client
flutter run \
  --dart-define=WIDGETSKETCH_SUPABASE_URL=https://supabase.deine-domain.de \
  --dart-define=WIDGETSKETCH_SUPABASE_ANON_KEY=dein-publishable-anon-key
```

---

## Produktiv-Checkliste für Self-Hoster

- **TLS/HTTPS erzwingen** (z. B. via Caddy, Traefik oder Nginx vor dem Supabase Kong/API-Gateway).
- **Anonyme Anmeldungen aktivieren** (`enable_anonymous_sign_ins = true` in `config.toml` / GoTrue-Env `GOTRUE_EXTERNAL_ANONYMOUS_USERS_ENABLED=true`) und **Rate-Limits** am Reverse-Proxy setzen.
- **Keine öffentlichen Storage-Buckets** – überprüfe, dass `storage.buckets.public` für `encrypted-blobs` immer `false` ist.
- **Regelmäßige TTL-Löschung** verifizieren, damit abgelaufene Ciphertexte nicht dauerhaft liegen bleiben.
