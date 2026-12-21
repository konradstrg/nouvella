-- ============================================================================
-- WidgetSketch (Nouvella) - Optional Hourly TTL Cleanup via pg_cron + pg_net
-- ============================================================================
-- Run this once in the Supabase SQL Editor (after deploying `cleanup-expired`
-- and setting `CLEANUP_CRON_SECRET` via `supabase secrets set`).
-- Replace `<PROJECT_REF>` and `<CLEANUP_CRON_SECRET>` before running.
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pg_cron;
CREATE EXTENSION IF NOT EXISTS pg_net;

SELECT cron.schedule(
  'widgetsketch-cleanup-expired-hourly',
  '15 * * * *',
  $$
  SELECT net.http_post(
    url := 'https://<PROJECT_REF>.supabase.co/functions/v1/cleanup-expired',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-cron-secret', '<CLEANUP_CRON_SECRET>'
    ),
    body := '{}'::jsonb
  );
  $$
);
