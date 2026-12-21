-- ============================================================================
-- WidgetSketch (Nouvella) - Initial E2EE-Compliant Database Schema
-- ============================================================================
-- SECURITY NOTICE:
-- This schema is part of an AI-assisted open-source scaffold and MUST undergo
-- manual review and a formal security audit before production deployment.
--
-- E2EE Principle:
-- The server only stores ciphertexts, nonces/IVs, TTL timestamps, public key
-- bundles, and minimal routing metadata. Plaintext drawings, notes, and
-- private cryptographic keys MUST NEVER reach this database.
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ----------------------------------------------------------------------------
-- 1. devices: Registered client devices for routing & push fanout
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.devices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  platform text NOT NULL CHECK (platform IN ('ios', 'android')),
  push_provider text CHECK (push_provider IN ('apns', 'fcm')),
  -- Store push token (or encrypted push token if using an additional KMS layer).
  -- Never expose this table to other users via RLS.
  push_token text,
  device_label text CHECK (char_length(device_label) <= 64),
  created_at timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_devices_user_id ON public.devices(user_id);

-- ----------------------------------------------------------------------------
-- 2. circles: Minimal group containers (couples, families, friends)
-- ----------------------------------------------------------------------------
-- Note: Circle names/avatars can be stored E2EE-encrypted in future versions.
-- Keep server-visible metadata minimal.
CREATE TABLE IF NOT EXISTS public.circles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_circles_created_by ON public.circles(created_by);

-- ----------------------------------------------------------------------------
-- 3. circle_members: Membership & roles within a circle
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.circle_members (
  circle_id uuid NOT NULL REFERENCES public.circles(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  role text NOT NULL DEFAULT 'member' CHECK (role IN ('owner', 'member')),
  joined_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (circle_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_circle_members_user_id ON public.circle_members(user_id);

-- Automatically register the creator of a circle as its 'owner'
CREATE OR REPLACE FUNCTION public.handle_new_circle_owner()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  INSERT INTO public.circle_members (circle_id, user_id, role)
  VALUES (NEW.id, NEW.created_by, 'owner')
  ON CONFLICT (circle_id, user_id) DO NOTHING;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_circles_add_owner ON public.circles;
CREATE TRIGGER trg_circles_add_owner
  AFTER INSERT ON public.circles
  FOR EACH ROW
  EXECUTE FUNCTION public.handle_new_circle_owner();

-- ----------------------------------------------------------------------------
-- 4. key_bundles: Public cryptographic material per device (NO private keys!)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.key_bundles (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  device_id uuid NOT NULL REFERENCES public.devices(id) ON DELETE CASCADE,
  -- Base64-encoded public identity key (e.g. X25519 / Ed25519)
  identity_pub_key text NOT NULL CHECK (char_length(identity_pub_key) BETWEEN 32 AND 512),
  -- Base64-encoded signed prekey (X25519)
  signed_prekey text NOT NULL CHECK (char_length(signed_prekey) BETWEEN 32 AND 512),
  -- Optional signature over signed_prekey by identity key (for future X3DH verification)
  signed_prekey_sig text CHECK (signed_prekey_sig IS NULL OR char_length(signed_prekey_sig) <= 512),
  key_version integer NOT NULL DEFAULT 1 CHECK (key_version >= 1),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (device_id)
);

CREATE INDEX IF NOT EXISTS idx_key_bundles_user_id ON public.key_bundles(user_id);

-- ----------------------------------------------------------------------------
-- 5. encrypted_messages: Ephemeral E2EE envelopes with strict TTL
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.encrypted_messages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  circle_id uuid NOT NULL REFERENCES public.circles(id) ON DELETE CASCADE,
  sender_device_id uuid NOT NULL REFERENCES public.devices(id) ON DELETE CASCADE,
  -- Nullable when using a shared group envelope; set for per-device pairwise envelopes
  recipient_device_id uuid REFERENCES public.devices(id) ON DELETE CASCADE,
  envelope_version smallint NOT NULL DEFAULT 1 CHECK (envelope_version >= 1),
  -- Base64-encoded AEAD nonce/IV (e.g. 12 bytes for AES-GCM, 24 bytes for XChaCha20-Poly1305)
  nonce text NOT NULL CHECK (char_length(nonce) BETWEEN 12 AND 128),
  -- Base64-encoded AEAD ciphertext (inline for compact stroke payloads, or metadata/key-wrap when storage_path is set)
  ciphertext text NOT NULL CHECK (char_length(ciphertext) BETWEEN 1 AND 262144),
  -- Optional path in private bucket 'encrypted-blobs': <circle_id>/<message_id>.bin
  storage_path text CHECK (
    storage_path IS NULL
    OR storage_path ~ '^[0-9a-fA-F-]{36}/[0-9a-fA-F-]{36}\.bin$'
  ),
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '7 days'),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT chk_expires_after_created CHECK (expires_at > created_at),
  -- Cap maximum retention at 30 days to enforce ephemeral relay semantics
  CONSTRAINT chk_max_ttl_30_days CHECK (expires_at <= created_at + interval '30 days')
);

CREATE INDEX IF NOT EXISTS idx_encrypted_messages_circle_created
  ON public.encrypted_messages(circle_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_encrypted_messages_recipient
  ON public.encrypted_messages(recipient_device_id, created_at DESC)
  WHERE recipient_device_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_encrypted_messages_expires_at
  ON public.encrypted_messages(expires_at);

-- ----------------------------------------------------------------------------
-- 6. Private Storage Bucket for Larger Encrypted Blobs
-- ----------------------------------------------------------------------------
-- Path convention: <circle_id>/<message_id>.bin
-- public = false guarantees no unauthenticated public URLs exist.
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'encrypted-blobs',
  'encrypted-blobs',
  false,
  2097152, -- 2 MiB
  ARRAY['application/octet-stream']
)
ON CONFLICT (id) DO UPDATE
SET public = false,
    file_size_limit = EXCLUDED.file_size_limit,
    allowed_mime_types = EXCLUDED.allowed_mime_types;
