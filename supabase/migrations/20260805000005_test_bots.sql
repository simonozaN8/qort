-- =============================================================================
-- QORT: Blitz test botai (super admin)
-- Paleiskite SQL Editor → Run
-- =============================================================================

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS is_test_bot boolean DEFAULT false;

CREATE INDEX IF NOT EXISTS idx_profiles_test_bot
  ON public.profiles (is_test_bot)
  WHERE is_test_bot = true;

-- Unikalus dalyvis lobby'je (ON CONFLICT / saugumas)
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conname = 'blitz_participants_lobby_user_unique'
  ) THEN
    ALTER TABLE public.blitz_participants
      ADD CONSTRAINT blitz_participants_lobby_user_unique
      UNIQUE (lobby_id, user_id);
  END IF;
EXCEPTION
  WHEN unique_violation THEN
    NULL; -- jau yra dublikatų — praleidžiame
END $$;

-- -----------------------------------------------------------------------------
-- Sukurti N test botus (auth.users + profiles.is_test_bot)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.create_test_bots(p_count integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_bots jsonb := '[]'::jsonb;
  v_new_id uuid;
  v_bp integer;
  v_nickname text;
  v_email text;
  v_instance_id uuid;
  i integer;
BEGIN
  IF p_count IS NULL OR p_count < 1 OR p_count > 32 THEN
    RAISE EXCEPTION 'p_count turi būti 1–32';
  END IF;

  SELECT id INTO v_instance_id FROM auth.instances LIMIT 1;
  IF v_instance_id IS NULL THEN
    v_instance_id := '00000000-0000-0000-0000-000000000000'::uuid;
  END IF;

  FOR i IN 1..p_count LOOP
    v_new_id := gen_random_uuid();
    v_bp := 100 + (random() * 1900)::integer;
    v_nickname := 'Bot_' || substring(v_new_id::text, 1, 6);
    v_email := lower(v_nickname) || '@test.local';

    -- INSERT į auth.users
    INSERT INTO auth.users (
      id, instance_id, aud, role, email, encrypted_password,
      email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
      created_at, updated_at, confirmation_token, recovery_token,
      email_change_token_new, email_change
    ) VALUES (
      v_new_id, v_instance_id, 'authenticated', 'authenticated', v_email,
      crypt('test-bot-password', gen_salt('bf')),
      now(),
      '{"provider":"email","providers":["email"]}'::jsonb,
      jsonb_build_object('nickname', v_nickname, 'is_test_bot', true),
      now(), now(), '', '', '', ''
    );

    -- INSERT į auth.identities
    INSERT INTO auth.identities (
      id, user_id, identity_data, provider, provider_id,
      last_sign_in_at, created_at, updated_at
    ) VALUES (
      v_new_id, v_new_id,
      jsonb_build_object('sub', v_new_id::text, 'email', v_email),
      'email', v_new_id::text,
      now(), now(), now()
    );

    -- handle_new_user trigger sukūrė profile - atnaujinam
    UPDATE public.profiles
    SET
      nickname = v_nickname,
      email = v_email,
      blitz_points = v_bp,
      is_test_bot = true,
      onboarding_complete = true
    WHERE id = v_new_id;

    v_bots := v_bots || jsonb_build_object(
      'id', v_new_id,
      'nickname', v_nickname,
      'bp', v_bp
    );
  END LOOP;

  RETURN v_bots;
END;
$function$;

-- -----------------------------------------------------------------------------
-- Prijungti botus prie lobby
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.join_bots_to_lobby(
  p_lobby_id uuid,
  p_bot_ids uuid[]
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_bot_id uuid;
  v_bp integer;
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND is_super_admin = true
  ) THEN
    RAISE EXCEPTION 'Tik super admin gali jungti test botus';
  END IF;

  FOREACH v_bot_id IN ARRAY p_bot_ids LOOP
    IF NOT EXISTS (
      SELECT 1 FROM public.profiles
      WHERE id = v_bot_id AND is_test_bot = true
    ) THEN
      CONTINUE;
    END IF;

    SELECT blitz_points INTO v_bp
    FROM public.profiles
    WHERE id = v_bot_id;

    INSERT INTO public.blitz_participants (lobby_id, user_id, bp_snapshot)
    VALUES (p_lobby_id, v_bot_id, COALESCE(v_bp, 0))
    ON CONFLICT (lobby_id, user_id) DO NOTHING;
  END LOOP;
END;
$$;

-- -----------------------------------------------------------------------------
-- Ištrinti visus test botus
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cleanup_test_bots()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ids uuid[];
  v_count integer;
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND is_super_admin = true
  ) THEN
    RAISE EXCEPTION 'Tik super admin gali valyti test botus';
  END IF;

  SELECT array_agg(id) INTO v_ids
  FROM public.profiles
  WHERE is_test_bot = true;

  IF v_ids IS NULL OR array_length(v_ids, 1) IS NULL THEN
    RETURN 0;
  END IF;

  v_count := array_length(v_ids, 1);

  -- CASCADE: profiles → blitz_participants; matches player refs → SET NULL
  DELETE FROM auth.users WHERE id = ANY (v_ids);

  RETURN v_count;
END;
$$;

GRANT EXECUTE ON FUNCTION public.create_test_bots(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.join_bots_to_lobby(uuid, uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cleanup_test_bots() TO authenticated;
