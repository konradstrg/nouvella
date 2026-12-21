-- ============================================================================
-- WidgetSketch (Nouvella) - Short-Lived Circle Invites (Self-Join RPC)
-- ============================================================================
-- Allows circle owners to generate short-lived invite codes and other users
-- to join a circle without exposing `circle_members` to arbitrary INSERTs.
--
-- Security design:
-- - Only the SHA-256 hex digest (`code_hash`) of a client-generated random
--   invite code is stored in the database.
-- - Creation and redemption happen via SECURITY DEFINER functions with
--   `SET search_path = ''` and row-level locking (`FOR UPDATE`).
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.circle_invites (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  circle_id uuid NOT NULL REFERENCES public.circles(id) ON DELETE CASCADE,
  code_hash text NOT NULL UNIQUE CHECK (code_hash ~ '^[0-9a-f]{64}$'),
  created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  max_uses integer NOT NULL DEFAULT 5 CHECK (max_uses BETWEEN 1 AND 50),
  uses_count integer NOT NULL DEFAULT 0 CHECK (uses_count >= 0 AND uses_count <= max_uses),
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '24 hours'),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT chk_invite_expires_after_created CHECK (expires_at > created_at),
  CONSTRAINT chk_invite_max_ttl_7_days CHECK (expires_at <= created_at + interval '7 days')
);

CREATE INDEX IF NOT EXISTS idx_circle_invites_circle_id
  ON public.circle_invites(circle_id);
CREATE INDEX IF NOT EXISTS idx_circle_invites_expires_at
  ON public.circle_invites(expires_at);

ALTER TABLE public.circle_invites ENABLE ROW LEVEL SECURITY;

-- Only circle owners can inspect or revoke active invites for their circle
CREATE POLICY "circle_invites_select_owner"
  ON public.circle_invites FOR SELECT
  TO authenticated
  USING (public.is_circle_owner(circle_id));

CREATE POLICY "circle_invites_delete_owner"
  ON public.circle_invites FOR DELETE
  TO authenticated
  USING (public.is_circle_owner(circle_id));

-- ----------------------------------------------------------------------------
-- RPC: create_circle_invite
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.create_circle_invite(
  p_circle_id uuid,
  p_code_hash text,
  p_ttl_hours integer DEFAULT 24,
  p_max_uses integer DEFAULT 5
)
RETURNS TABLE (
  invite_id uuid,
  circle_id uuid,
  expires_at timestamptz,
  max_uses integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_expires timestamptz;
  v_id uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF NOT public.is_circle_owner(p_circle_id) THEN
    RAISE EXCEPTION 'Only circle owners can create invites';
  END IF;

  IF p_code_hash IS NULL OR p_code_hash !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'Invalid invite code hash format';
  END IF;

  IF p_ttl_hours < 1 OR p_ttl_hours > 168 THEN
    RAISE EXCEPTION 'TTL must be between 1 and 168 hours';
  END IF;

  IF p_max_uses < 1 OR p_max_uses > 50 THEN
    RAISE EXCEPTION 'max_uses must be between 1 and 50';
  END IF;

  v_expires := now() + make_interval(hours => p_ttl_hours);

  INSERT INTO public.circle_invites (
    circle_id,
    code_hash,
    created_by,
    max_uses,
    expires_at
  )
  VALUES (
    p_circle_id,
    p_code_hash,
    v_uid,
    p_max_uses,
    v_expires
  )
  RETURNING id INTO v_id;

  RETURN QUERY
  SELECT v_id, p_circle_id, v_expires, p_max_uses;
END;
$$;

-- ----------------------------------------------------------------------------
-- RPC: join_circle_by_invite
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.join_circle_by_invite(
  p_code_hash text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_invite public.circle_invites%ROWTYPE;
  v_already_member boolean;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF p_code_hash IS NULL OR p_code_hash !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'Invalid invite code';
  END IF;

  SELECT *
  INTO v_invite
  FROM public.circle_invites
  WHERE code_hash = p_code_hash
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invite code not found or revoked';
  END IF;

  IF v_invite.expires_at <= now() THEN
    RAISE EXCEPTION 'Invite code has expired';
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.circle_members cm
    WHERE cm.circle_id = v_invite.circle_id
      AND cm.user_id = v_uid
  )
  INTO v_already_member;

  IF v_already_member THEN
    RETURN v_invite.circle_id;
  END IF;

  IF v_invite.uses_count >= v_invite.max_uses THEN
    RAISE EXCEPTION 'Invite code usage limit reached';
  END IF;

  INSERT INTO public.circle_members (circle_id, user_id, role)
  VALUES (v_invite.circle_id, v_uid, 'member')
  ON CONFLICT (circle_id, user_id) DO NOTHING;

  UPDATE public.circle_invites
  SET uses_count = uses_count + 1
  WHERE id = v_invite.id;

  RETURN v_invite.circle_id;
END;
$$;

REVOKE ALL ON FUNCTION public.create_circle_invite(uuid, text, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.join_circle_by_invite(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.create_circle_invite(uuid, text, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.join_circle_by_invite(text) TO authenticated;
