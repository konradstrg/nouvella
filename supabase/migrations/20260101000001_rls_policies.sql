-- ============================================================================
-- WidgetSketch (Nouvella) - Strict Row Level Security (RLS) Policies
-- ============================================================================
-- SECURITY NOTICE:
-- Review and audit every policy carefully before production use.
-- Helper functions use SECURITY DEFINER with an empty search_path to prevent
-- RLS infinite recursion and search_path hijacking.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- Helper Functions (SECURITY DEFINER, search_path = '')
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.is_circle_member(p_circle_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.circle_members cm
    WHERE cm.circle_id = p_circle_id
      AND cm.user_id = auth.uid()
  );
$$;

CREATE OR REPLACE FUNCTION public.is_circle_owner(p_circle_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.circle_members cm
    WHERE cm.circle_id = p_circle_id
      AND cm.user_id = auth.uid()
      AND cm.role = 'owner'
  );
$$;

CREATE OR REPLACE FUNCTION public.owns_device(p_device_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.devices d
    WHERE d.id = p_device_id
      AND d.user_id = auth.uid()
  );
$$;

CREATE OR REPLACE FUNCTION public.shares_circle_with(p_other_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.circle_members mine
    JOIN public.circle_members theirs
      ON mine.circle_id = theirs.circle_id
    WHERE mine.user_id = auth.uid()
      AND theirs.user_id = p_other_user_id
  );
$$;

-- Restrict helper execution to authenticated users only
REVOKE ALL ON FUNCTION public.is_circle_member(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.is_circle_owner(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.owns_device(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.shares_circle_with(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.is_circle_member(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_circle_owner(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.owns_device(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.shares_circle_with(uuid) TO authenticated;

-- ----------------------------------------------------------------------------
-- Enable RLS on all application tables
-- ----------------------------------------------------------------------------
ALTER TABLE public.devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.circles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.circle_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.key_bundles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.encrypted_messages ENABLE ROW LEVEL SECURITY;

-- ----------------------------------------------------------------------------
-- Policies: public.devices (strictly owner-only to protect push tokens)
-- ----------------------------------------------------------------------------
CREATE POLICY "devices_select_own"
  ON public.devices FOR SELECT
  TO authenticated
  USING (user_id = auth.uid());

CREATE POLICY "devices_insert_own"
  ON public.devices FOR INSERT
  TO authenticated
  WITH CHECK (user_id = auth.uid());

CREATE POLICY "devices_update_own"
  ON public.devices FOR UPDATE
  TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

CREATE POLICY "devices_delete_own"
  ON public.devices FOR DELETE
  TO authenticated
  USING (user_id = auth.uid());

-- ----------------------------------------------------------------------------
-- Policies: public.circles
-- ----------------------------------------------------------------------------
CREATE POLICY "circles_select_member"
  ON public.circles FOR SELECT
  TO authenticated
  USING (public.is_circle_member(id) OR created_by = auth.uid());

CREATE POLICY "circles_insert_authenticated"
  ON public.circles FOR INSERT
  TO authenticated
  WITH CHECK (created_by = auth.uid());

CREATE POLICY "circles_update_owner"
  ON public.circles FOR UPDATE
  TO authenticated
  USING (public.is_circle_owner(id))
  WITH CHECK (public.is_circle_owner(id));

CREATE POLICY "circles_delete_owner"
  ON public.circles FOR DELETE
  TO authenticated
  USING (public.is_circle_owner(id));

-- ----------------------------------------------------------------------------
-- Policies: public.circle_members
-- ----------------------------------------------------------------------------
CREATE POLICY "circle_members_select_same_circle"
  ON public.circle_members FOR SELECT
  TO authenticated
  USING (public.is_circle_member(circle_id));

-- Only circle owners can directly add members.
-- TODO(audit): Implement a signed/short-lived invite token RPC for self-join flows.
CREATE POLICY "circle_members_insert_owner"
  ON public.circle_members FOR INSERT
  TO authenticated
  WITH CHECK (public.is_circle_owner(circle_id));

CREATE POLICY "circle_members_update_owner"
  ON public.circle_members FOR UPDATE
  TO authenticated
  USING (public.is_circle_owner(circle_id))
  WITH CHECK (public.is_circle_owner(circle_id));

-- Members may leave a circle themselves, or the owner may remove them
CREATE POLICY "circle_members_delete_self_or_owner"
  ON public.circle_members FOR DELETE
  TO authenticated
  USING (user_id = auth.uid() OR public.is_circle_owner(circle_id));

-- ----------------------------------------------------------------------------
-- Policies: public.key_bundles
-- ----------------------------------------------------------------------------
-- Public keys may only be fetched by oneself or users sharing at least one circle
CREATE POLICY "key_bundles_select_self_or_circle_peer"
  ON public.key_bundles FOR SELECT
  TO authenticated
  USING (user_id = auth.uid() OR public.shares_circle_with(user_id));

-- Only the owner of both user_id and device_id may publish/rotate a key bundle
CREATE POLICY "key_bundles_insert_own_device"
  ON public.key_bundles FOR INSERT
  TO authenticated
  WITH CHECK (
    user_id = auth.uid()
    AND public.owns_device(device_id)
  );

CREATE POLICY "key_bundles_update_own_device"
  ON public.key_bundles FOR UPDATE
  TO authenticated
  USING (
    user_id = auth.uid()
    AND public.owns_device(device_id)
  )
  WITH CHECK (
    user_id = auth.uid()
    AND public.owns_device(device_id)
  );

CREATE POLICY "key_bundles_delete_own_device"
  ON public.key_bundles FOR DELETE
  TO authenticated
  USING (
    user_id = auth.uid()
    AND public.owns_device(device_id)
  );

-- ----------------------------------------------------------------------------
-- Policies: public.encrypted_messages
-- ----------------------------------------------------------------------------
-- Only members of the circle may read non-expired messages.
-- If recipient_device_id is specified, only the sender device owner or
-- recipient device owner may read that envelope.
CREATE POLICY "encrypted_messages_select_member"
  ON public.encrypted_messages FOR SELECT
  TO authenticated
  USING (
    public.is_circle_member(circle_id)
    AND expires_at > now()
    AND (
      recipient_device_id IS NULL
      OR public.owns_device(recipient_device_id)
      OR public.owns_device(sender_device_id)
    )
  );

-- Only a circle member using one of their own registered devices may insert.
-- If recipient_device_id is set, verify the recipient belongs to the same circle.
CREATE POLICY "encrypted_messages_insert_member_own_device"
  ON public.encrypted_messages FOR INSERT
  TO authenticated
  WITH CHECK (
    public.is_circle_member(circle_id)
    AND public.owns_device(sender_device_id)
    AND (
      recipient_device_id IS NULL
      OR EXISTS (
        SELECT 1
        FROM public.devices d
        JOIN public.circle_members cm
          ON cm.user_id = d.user_id
        WHERE d.id = recipient_device_id
          AND cm.circle_id = encrypted_messages.circle_id
      )
    )
  );

-- Senders may delete their own envelopes; expired envelopes are purged by cleanup-expired (service_role)
CREATE POLICY "encrypted_messages_delete_sender"
  ON public.encrypted_messages FOR DELETE
  TO authenticated
  USING (public.owns_device(sender_device_id));

-- ----------------------------------------------------------------------------
-- Storage Policies: private bucket 'encrypted-blobs'
-- Path convention: <circle_id>/<message_id>.bin
-- ----------------------------------------------------------------------------
CREATE POLICY "encrypted_blobs_select_circle_member"
  ON storage.objects FOR SELECT
  TO authenticated
  USING (
    bucket_id = 'encrypted-blobs'
    AND (storage.foldername(name))[1] ~ '^[0-9a-fA-F-]{36}$'
    AND public.is_circle_member(((storage.foldername(name))[1])::uuid)
  );

CREATE POLICY "encrypted_blobs_insert_circle_member"
  ON storage.objects FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'encrypted-blobs'
    AND name ~ '^[0-9a-fA-F-]{36}/[0-9a-fA-F-]{36}\.bin$'
    AND public.is_circle_member(((storage.foldername(name))[1])::uuid)
  );

CREATE POLICY "encrypted_blobs_delete_owner"
  ON storage.objects FOR DELETE
  TO authenticated
  USING (
    bucket_id = 'encrypted-blobs'
    AND owner = auth.uid()
  );
