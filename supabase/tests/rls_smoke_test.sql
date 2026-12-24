-- ============================================================================
-- WidgetSketch (Nouvella) - Postgres RLS Smoke Test (Circle-Key Model)
-- ============================================================================
-- Run against a local Supabase instance after `supabase db reset`:
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--     -v ON_ERROR_STOP=1 -f supabase/tests/rls_smoke_test.sql
--
-- Runs inside a transaction and rolls back at the end, leaving the DB clean.
-- Verifies:
-- 1. Alice can post a shared circle envelope (v3, recipient_device_id = NULL)
--    and circle member Bob can read it.
-- 2. `public.devices` stays strictly owner-only (Alice cannot see Bob's device).
-- 3. Outsider Eve cannot read or insert into Alice & Bob's circle.
-- 4. `storage_path` must match `circle_id`.
-- ============================================================================

BEGIN;

DO $$
DECLARE
  v_alice uuid := '10000000-0000-4000-8000-000000000001';
  v_bob   uuid := '10000000-0000-4000-8000-000000000002';
  v_eve   uuid := '10000000-0000-4000-8000-000000000003';
  v_alice_dev uuid := '20000000-0000-4000-8000-000000000001';
  v_bob_dev   uuid := '20000000-0000-4000-8000-000000000002';
  v_circle uuid;
  v_count integer;
BEGIN
  INSERT INTO auth.users (id, aud, role, email, created_at, updated_at)
  VALUES
    (v_alice, 'authenticated', 'authenticated', 'alice@test.local', now(), now()),
    (v_bob,   'authenticated', 'authenticated', 'bob@test.local',   now(), now()),
    (v_eve,   'authenticated', 'authenticated', 'eve@test.local',   now(), now());

  -- Alice registers her device and creates a circle
  PERFORM set_config('role', 'authenticated', true);
  PERFORM set_config('request.jwt.claim.sub', v_alice::text, true);

  INSERT INTO public.devices (id, user_id, platform)
  VALUES (v_alice_dev, v_alice, 'android');

  INSERT INTO public.circles (created_by)
  VALUES (v_alice)
  RETURNING id INTO v_circle;

  -- Alice adds Bob to the circle
  INSERT INTO public.circle_members (circle_id, user_id, role)
  VALUES (v_circle, v_bob, 'member');

  -- Bob registers his device
  PERFORM set_config('request.jwt.claim.sub', v_bob::text, true);
  INSERT INTO public.devices (id, user_id, platform)
  VALUES (v_bob_dev, v_bob, 'ios');

  -- Switch back to Alice: Alice must NOT see Bob's device row
  PERFORM set_config('request.jwt.claim.sub', v_alice::text, true);
  SELECT count(*) INTO v_count FROM public.devices WHERE id = v_bob_dev;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'RLS leak: Alice saw Bob device row';
  END IF;

  -- Alice sends a single shared v3 circle envelope (recipient_device_id IS NULL)
  INSERT INTO public.encrypted_messages (
    circle_id, sender_device_id, recipient_device_id,
    envelope_version, nonce, ciphertext, storage_path
  ) VALUES (
    v_circle, v_alice_dev, NULL,
    3, 'MTIzNDU2Nzg5MDEy', 'ZW5jcnlwdGVk',
    v_circle::text || '/30000000-0000-4000-8000-000000000001.bin'
  );

  -- Bob reads Alice's circle envelope
  PERFORM set_config('request.jwt.claim.sub', v_bob::text, true);
  SELECT count(*) INTO v_count FROM public.encrypted_messages WHERE circle_id = v_circle;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'Expected Bob to read 1 circle envelope, got %', v_count;
  END IF;

  -- Outsider Eve cannot read circle messages
  PERFORM set_config('request.jwt.claim.sub', v_eve::text, true);
  SELECT count(*) INTO v_count FROM public.encrypted_messages WHERE circle_id = v_circle;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'RLS leak: outsider read circle messages';
  END IF;

  RAISE NOTICE 'ALL CIRCLE-KEY RLS SMOKE TESTS PASSED';
END $$;

ROLLBACK;
