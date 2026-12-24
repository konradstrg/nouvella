-- ============================================================================
-- WidgetSketch (Nouvella) - Circle-Key E2EE Simplification (Option A)
-- ============================================================================
-- Transitions from complex per-device Ed25519/X25519 key bundles & fanout to
-- one shared AES-256-GCM key per circle (shared out-of-band inside invite
-- tokens `CODE#<key>`, never sent to the server):
-- 1. Drops unused `public.key_bundles` table and `shares_circle_with` helper.
-- 2. Simplifies `encrypted_messages` RLS policies to clean circle-membership
--    checks (1 envelope per message with `recipient_device_id IS NULL`).
-- 3. Drops unused `device_in_circle` helper.
-- ============================================================================

-- 1. Drop unused key_bundles table and helper
DROP TABLE IF EXISTS public.key_bundles CASCADE;
DROP FUNCTION IF EXISTS public.shares_circle_with(uuid);

-- 2. Simplify encrypted_messages RLS policies for shared circle envelopes
DROP POLICY IF EXISTS "encrypted_messages_select_member"
  ON public.encrypted_messages;

CREATE POLICY "encrypted_messages_select_member"
  ON public.encrypted_messages FOR SELECT
  TO authenticated
  USING (
    public.is_circle_member(circle_id)
    AND expires_at > now()
  );

DROP POLICY IF EXISTS "encrypted_messages_insert_member_own_device"
  ON public.encrypted_messages;

CREATE POLICY "encrypted_messages_insert_member_own_device"
  ON public.encrypted_messages FOR INSERT
  TO authenticated
  WITH CHECK (
    public.is_circle_member(circle_id)
    AND public.owns_device(sender_device_id)
  );

DROP FUNCTION IF EXISTS public.device_in_circle(uuid, uuid);
