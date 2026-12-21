-- Local development seed file for WidgetSketch (Nouvella).
-- Intentionally contains NO plaintext user content and NO hardcoded private keys.
--
-- During local testing with `supabase start`, create test users via the app's
-- anonymous sign-in flow or the Supabase Studio Auth UI, then create circles
-- and upload public key bundles through the client so RLS policies are exercised
-- identically to production.

-- Verify required storage bucket exists (created in 20260101000000_init_schema.sql)
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM storage.buckets WHERE id = 'encrypted-blobs'
  ) THEN
    RAISE NOTICE 'Bucket encrypted-blobs does not exist yet. Run migrations first.';
  END IF;
END $$;
