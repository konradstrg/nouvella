-- ============================================================================
-- WidgetSketch (Nouvella) - Enable Supabase Realtime for encrypted_messages
-- ============================================================================
-- Allows connected clients to receive instant INSERT notifications for new
-- encrypted envelopes in their circles without requiring Firebase/APNs while
-- the app is open.
--
-- Security note:
-- Supabase Realtime respects the existing RLS SELECT policy on
-- `public.encrypted_messages`, so clients only receive events for circles they
-- belong to (and only ciphertext/nonce metadata, never plaintext).
-- ============================================================================

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime'
  ) AND NOT EXISTS (
    SELECT 1
    FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime'
      AND schemaname = 'public'
      AND tablename = 'encrypted_messages'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.encrypted_messages;
  END IF;
END $$;
