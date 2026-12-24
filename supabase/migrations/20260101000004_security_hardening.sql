-- ============================================================================
-- WidgetSketch (Nouvella) - Security & RLS Hardening Migration
-- ============================================================================
-- Fixes & hardening applied in Phase 1:
-- 1. Fixes cross-user `encrypted_messages` INSERT RLS bug:
--    `public.devices` is strictly owner-only under RLS, so direct subqueries
--    against `public.devices` inside the `encrypted_messages` INSERT policy
--    returned 0 rows for other circle members' devices. Replaced with a
--    caller-scoped `SECURITY DEFINER` helper `public.device_in_circle(...)`.
-- 2. Enforces v2 security invariants on new/updated rows (`NOT VALID` preserves
--    compatibility with any existing legacy test rows during `db push`):
--    - `key_bundles.signed_prekey_sig` is required (prevents null-signature bypass)
--    - `encrypted_messages.envelope_version >= 2` (prevents v1 downgrade)
--    - `encrypted_messages.storage_path` prefix matches `circle_id`
-- 3. Adds partial index on `encrypted_messages(storage_path)` to support safe
--    shared-blob reference checks in `cleanup-expired`.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Caller-scoped SECURITY DEFINER helper for cross-user device membership
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.device_in_circle(
  p_device_id uuid,
  p_circle_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.circle_members caller_cm
    JOIN public.circle_members target_cm
      ON target_cm.circle_id = caller_cm.circle_id
    JOIN public.devices d
      ON d.user_id = target_cm.user_id
    WHERE caller_cm.circle_id = p_circle_id
      AND caller_cm.user_id = auth.uid()
      AND d.id = p_device_id
  );
$$;

REVOKE ALL ON FUNCTION public.device_in_circle(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.device_in_circle(uuid, uuid) TO authenticated;

-- Replace the broken cross-user INSERT policy on encrypted_messages
DROP POLICY IF EXISTS "encrypted_messages_insert_member_own_device"
  ON public.encrypted_messages;

CREATE POLICY "encrypted_messages_insert_member_own_device"
  ON public.encrypted_messages FOR INSERT
  TO authenticated
  WITH CHECK (
    public.is_circle_member(circle_id)
    AND public.owns_device(sender_device_id)
    AND (
      recipient_device_id IS NULL
      OR public.device_in_circle(recipient_device_id, circle_id)
    )
  );

-- ----------------------------------------------------------------------------
-- 2. Enforce v2 cryptographic metadata invariants for new/updated rows
-- ----------------------------------------------------------------------------
ALTER TABLE public.key_bundles
  DROP CONSTRAINT IF EXISTS chk_key_bundles_signed_prekey_sig_required;
ALTER TABLE public.key_bundles
  ADD CONSTRAINT chk_key_bundles_signed_prekey_sig_required
  CHECK (
    signed_prekey_sig IS NOT NULL
    AND char_length(signed_prekey_sig) BETWEEN 64 AND 512
  ) NOT VALID;

ALTER TABLE public.encrypted_messages
  DROP CONSTRAINT IF EXISTS chk_encrypted_messages_min_v2;
ALTER TABLE public.encrypted_messages
  ADD CONSTRAINT chk_encrypted_messages_min_v2
  CHECK (envelope_version >= 2) NOT VALID;

ALTER TABLE public.encrypted_messages
  DROP CONSTRAINT IF EXISTS chk_storage_path_matches_circle;
ALTER TABLE public.encrypted_messages
  ADD CONSTRAINT chk_storage_path_matches_circle
  CHECK (
    storage_path IS NULL
    OR lower(split_part(storage_path, '/', 1)) = circle_id::text
  ) NOT VALID;

-- ----------------------------------------------------------------------------
-- 3. Support efficient shared-blob reference checks during TTL cleanup
-- ----------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_encrypted_messages_storage_path
  ON public.encrypted_messages(storage_path)
  WHERE storage_path IS NOT NULL;
