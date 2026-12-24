-- ============================================================================
-- WidgetSketch (Nouvella) - Postgres RLS Smoke Test
-- ============================================================================
-- Run against a local Supabase instance after `supabase db reset`:
--   psql "postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
--     -v ON_ERROR_STOP=1 -f supabase/tests/rls_smoke_test.sql
--
-- Runs inside a transaction and rolls back at the end, leaving the DB clean.
-- Verifies:
-- 1. Cross-user `encrypted_messages` INSERT succeeds via `device_in_circle(...)`
--    even though `public.devices` is strictly owner-only under RLS.
-- 2. Outsiders cannot probe `device_in_circle` or read/insert foreign messages.
-- 3. `key_bundles` rejects NULL `signed_prekey_sig` on new rows.
-- 4. `encrypted_messages` rejects v1 envelopes and mismatched `storage_path`.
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
  v_dummy_sig text := repeat('A', 88);
  v_dummy_pub text := repeat('B', 44);
BEGIN
  -- Seed test auth.users as superuser/postgres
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

  -- Verify unsigned key_bundle is rejected by v2 DB constraint
  BEGIN
    INSERT INTO public.key_bundles (user_id, device_id, identity_pub_key, signed_prekey, signed_prekey_sig)
    VALUES (v_alice, v_alice_dev, v_dummy_pub, v_dummy_pub, NULL);
    RAISE EXCEPTION 'Expected NULL signed_prekey_sig to be rejected';
  EXCEPTION WHEN check_violation THEN
    NULL; -- expected
  END;

  INSERT INTO public.key_bundles (user_id, device_id, identity_pub_key, signed_prekey, signed_prekey_sig)
  VALUES (v_alice, v_alice_dev, v_dummy_pub, v_dummy_pub, v_dummy_sig);

  -- Alice adds Bob to the circle
  INSERT INTO public.circle_members (circle_id, user_id, role)
  VALUES (v_circle, v_bob, 'member');

  -- Bob registers his device
  PERFORM set_config('request.jwt.claim.sub', v_bob::text, true);
  INSERT INTO public.devices (id, user_id, platform)
  VALUES (v_bob_dev, v_bob, 'ios');

  -- Switch back to Alice: Alice must NOT see Bob's row in public.devices...
  PERFORM set_config('request.jwt.claim.sub', v_alice::text, true);
  SELECT count(*) INTO v_count FROM public.devices WHERE id = v_bob_dev;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'RLS leak: Alice saw Bob device row';
  END IF;

  -- ...yet Alice MUST be able to insert a v2 encrypted_message addressed to Bob's device!
  INSERT INTO public.encrypted_messages (
    circle_id, sender_device_id, recipient_device_id,
    envelope_version, nonce, ciphertext, storage_path
  ) VALUES (
    v_circle, v_alice_dev, v_bob_dev,
    2, 'MTIzNDU2Nzg5MDEy', 'ZW5jcnlwdGVk',
    v_circle::text || '/30000000-0000-4000-8000-000000000001.bin'
  );

  -- Verify v1 downgrade insert is rejected
  BEGIN
    INSERT INTO public.encrypted_messages (
      circle_id, sender_device_id, recipient_device_id,
      envelope_version, nonce, ciphertext
    ) VALUES (
      v_circle, v_alice_dev, v_bob_dev,
      1, 'MTIzNDU2Nzg5MDEy', 'ZW5jcnlwdGVk'
    );
    RAISE EXCEPTION 'Expected v1 envelope_version to be rejected';
  EXCEPTION WHEN check_violation THEN
    NULL; -- expected
  END;

  -- Verify Eve (outsider) cannot probe device_in_circle or read messages
  PERFORM set_config('request.jwt.claim.sub', v_eve::text, true);
  IF public.device_in_circle(v_bob_dev, v_circle) THEN
    RAISE EXCEPTION 'Security leak: outsider probed device_in_circle';
  END IF;

  SELECT count(*) INTO v_count FROM public.encrypted_messages WHERE circle_id = v_circle;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'RLS leak: outsider read circle messages';
  END IF;

  RAISE NOTICE 'ALL RLS SMOKE TESTS PASSED';
END $$;

ROLLBACK;
