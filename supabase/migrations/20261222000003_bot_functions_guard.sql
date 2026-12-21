-- =============================================================================
-- Saugumas (E dalis): test botų funkcijos.
--
-- Kas buvo produkcijoje (2026-12-21):
--   * create_test_bots(p_count) — be jokios teisių patikros, EXECUTE turėjo
--     PUBLIC/anon. Bet kas (net neprisijungęs) galėjo kurti auth paskyras su
--     atsitiktiniu BP (100–2000).
--   * Visų botų slaptažodis buvo vienodas ir įrašytas viešame kode
--     ('test-bot-password'), el. paštas = lower(nickname) || '@test.local'.
--     Visi 54 esami botai turėjo šį slaptažodį, t. y. į bet kurią boto
--     paskyrą galėjo prisijungti bet kas.
--   * cleanup_test_bots() — be teisių patikros: bet kas galėjo ištrinti visus
--     botus kartu su jų mačais.
--   * add_bot_sport_if_missing, join_bots_to_tournament, join_bots_to_lobby —
--     vidinės patikros yra, bet EXECUTE turėjo anon.
--
-- Botų slaptažodžiu niekas nesijungia (patikrinta lib/, supabase/): botus
-- serveris tik įrašo į turnyrus / lobby, todėl atsitiktinis, niekam
-- nežinomas slaptažodis jų veikimo nekeičia.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. create_test_bots: tik super admin, atsitiktinis slaptažodis kiekvienam
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.create_test_bots(p_count integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_bots jsonb := '[]'::jsonb;
  v_new_id uuid;
  v_bp integer;
  v_nickname text;
  v_email text;
  v_instance_id uuid;
  i integer;
BEGIN
  IF NOT public.qort_caller_is_super_admin() THEN
    RAISE EXCEPTION 'Tik super admin gali kurti test botus'
      USING ERRCODE = '42501';
  END IF;

  IF p_count IS NULL OR p_count < 1 OR p_count > 32 THEN
    RAISE EXCEPTION 'p_count turi buti 1-32';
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

    INSERT INTO auth.users (
      id, instance_id, aud, role, email, encrypted_password,
      email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
      created_at, updated_at, confirmation_token, recovery_token,
      email_change_token_new, email_change
    ) VALUES (
      v_new_id, v_instance_id, 'authenticated', 'authenticated', v_email,
      -- atsitiktinis slaptažodis, niekur nesaugomas ir niekam nežinomas
      extensions.crypt(encode(extensions.gen_random_bytes(32), 'hex'),
                       extensions.gen_salt('bf')),
      now(),
      '{"provider":"email","providers":["email"]}'::jsonb,
      jsonb_build_object('nickname', v_nickname, 'is_test_bot', true),
      now(), now(), '', '', '', ''
    );

    INSERT INTO auth.identities (
      id, user_id, identity_data, provider, provider_id,
      last_sign_in_at, created_at, updated_at
    ) VALUES (
      v_new_id, v_new_id,
      jsonb_build_object('sub', v_new_id::text, 'email', v_email),
      'email', v_new_id::text,
      now(), now(), now()
    );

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
$$;

-- -----------------------------------------------------------------------------
-- 2. cleanup_test_bots: tik super admin (logika nepakeista)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cleanup_test_bots()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count integer;
  v_bot_ids uuid[];
BEGIN
  IF NOT public.qort_caller_is_super_admin() THEN
    RAISE EXCEPTION 'Tik super admin gali trinti test botus'
      USING ERRCODE = '42501';
  END IF;

  SELECT array_agg(id) INTO v_bot_ids
  FROM public.profiles
  WHERE is_test_bot = true;

  IF v_bot_ids IS NULL OR array_length(v_bot_ids, 1) IS NULL THEN
    RETURN 0;
  END IF;

  v_count := array_length(v_bot_ids, 1);

  DELETE FROM public.blitz_participants WHERE user_id = ANY(v_bot_ids);
  DELETE FROM public.matches
  WHERE player1_id = ANY(v_bot_ids) OR player2_id = ANY(v_bot_ids);
  DELETE FROM public.profiles WHERE id = ANY(v_bot_ids);
  DELETE FROM auth.identities WHERE user_id = ANY(v_bot_ids);
  DELETE FROM auth.users WHERE id = ANY(v_bot_ids);

  RETURN v_count;
END;
$$;

-- -----------------------------------------------------------------------------
-- 3. Esamiems botams — atsitiktiniai slaptažodžiai (kiekvienam skirtingas)
-- -----------------------------------------------------------------------------
UPDATE auth.users u
SET encrypted_password = extensions.crypt(
      encode(extensions.gen_random_bytes(32), 'hex'),
      extensions.gen_salt('bf')),
    updated_at = now()
FROM public.profiles p
WHERE p.id = u.id
  AND p.is_test_bot = true;

-- -----------------------------------------------------------------------------
-- 4. Teisės
-- -----------------------------------------------------------------------------
REVOKE EXECUTE ON FUNCTION public.create_test_bots(integer) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.cleanup_test_bots() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.join_bots_to_tournament(uuid, integer, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.join_bots_to_lobby(uuid, uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_test_bots(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cleanup_test_bots() TO authenticated;
GRANT EXECUTE ON FUNCTION public.join_bots_to_tournament(uuid, integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.join_bots_to_lobby(uuid, uuid[]) TO authenticated;

-- Kviečiama tik iš serverio funkcijų (join_bots_to_tournament)
REVOKE EXECUTE ON FUNCTION public.add_bot_sport_if_missing(uuid, text, integer)
  FROM PUBLIC, anon, authenticated;
