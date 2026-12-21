-- =============================================================================
-- Testai migracijai 20261222000001_rls_cleanup.sql.
--
-- NIEKO NEIŠSAUGO: paleidžiama vienoje transakcijoje kartu su migracija ir
-- baigiama priverstine klaida 'ALL_TESTS_PASSED' (tada viskas atšaukiama).
-- Bet koks kitas klaidos tekstas = testas nepraėjo (FAIL: ...).
--
-- Paleidimas (iš projekto šaknies):
--   supabase/tests/run_rls_cleanup_test.sh
--
-- Fiktyvūs įrašai (turnyrai, mačai, lobby) kuriami transakcijoje kaip
-- postgres; naudotojai — esami eiliniai profiliai (ne admin, ne botai),
-- jų vardu veikiama per SET LOCAL ROLE authenticated + request.jwt.claims.
-- =============================================================================

-- ---- Fiktyvūs duomenys (postgres) -------------------------------------------
DO $$
DECLARE
  u uuid[];
  v_s uuid;
  v_t uuid; v_t2 uuid; v_l uuid;
  v_m1 uuid; v_m2 uuid; v_m4 uuid; v_m5 uuid; v_ml uuid; v_mx uuid;
BEGIN
  SELECT array_agg(id ORDER BY created_at NULLS LAST, id) INTO u FROM (
    SELECT p.id, p.created_at FROM public.profiles p
    JOIN auth.users au ON au.id = p.id
    WHERE COALESCE(p.is_super_admin, false) = false
      AND COALESCE(p.is_admin, false) = false
      AND lower(COALESCE(p.role, '')) NOT IN ('admin', 'superadmin')
      AND COALESCE(p.is_test_bot, false) = false
    ORDER BY p.created_at NULLS LAST, p.id
    LIMIT 6
  ) x;
  IF COALESCE(array_length(u, 1), 0) < 6 THEN
    RAISE EXCEPTION 'SETUP: reikia 6 eilinių naudotojų, rasta %', COALESCE(array_length(u, 1), 0);
  END IF;
  SELECT id INTO v_s FROM public.profiles WHERE is_super_admin = true LIMIT 1;

  -- O = turnyro savininkas, B/C = dalyviai, D = pašalinis, H = lobby host, E = registruosis
  PERFORM set_config('qt.o', u[1]::text, true);
  PERFORM set_config('qt.b', u[2]::text, true);
  PERFORM set_config('qt.c', u[3]::text, true);
  PERFORM set_config('qt.d', u[4]::text, true);
  PERFORM set_config('qt.h', u[5]::text, true);
  PERFORM set_config('qt.e', u[6]::text, true);
  PERFORM set_config('qt.s', COALESCE(v_s::text, ''), true);

  INSERT INTO public.tournaments (name, sport, owner_id, status, start_date, end_date, max_participants, min_rp, max_rp, min_xp, entry_fee)
  VALUES ('RLS TEST T', 'tennis', u[1], 'open', now() + interval '7 days', now() + interval '8 days', 32, NULL, NULL, 0, 0)
  RETURNING id INTO v_t;
  INSERT INTO public.tournaments (name, sport, owner_id, status)
  VALUES ('RLS TEST DRAFT', 'tennis', u[1], 'draft')
  RETURNING id INTO v_t2;

  INSERT INTO public.tournament_participants (tournament_id, user_id, status)
  VALUES (v_t, u[2], 'confirmed'), (v_t, u[3], 'confirmed');

  INSERT INTO public.matches (tournament_id, stage, round, match_num, player1_id, player2_id, status, winner_id)
  VALUES (v_t, 'S1', 1, 1, u[2], u[3], 'completed', u[2]) RETURNING id INTO v_m1;
  INSERT INTO public.matches (tournament_id, stage, round, match_num, status)
  VALUES (v_t, 'S1', 2, 1, 'pending') RETURNING id INTO v_m2;
  INSERT INTO public.matches (tournament_id, stage, round, match_num, player1_id, player2_id, status, scheduled_time)
  VALUES (v_t, 'S1', 1, 3, u[2], u[3], 'pending', now() - interval '1 hour') RETURNING id INTO v_m4;
  INSERT INTO public.matches (tournament_id, stage, round, match_num, player1_id, player2_id, status, scheduled_time)
  VALUES (v_t, 'S1', 1, 4, u[2], u[3], 'pending', now() + interval '1 day') RETURNING id INTO v_m5;
  INSERT INTO public.matches (tournament_id, stage, round, match_num, player1_id, player2_id, status)
  VALUES (v_t, 'S1', 1, 5, u[2], u[3], 'pending') RETURNING id INTO v_mx;

  INSERT INTO public.blitz_lobbies (host_id, sport, format, expires_at, status)
  VALUES (u[5], 'tennis', '1v1', now() + interval '1 day', 'in_progress') RETURNING id INTO v_l;
  INSERT INTO public.matches (player1_id, player2_id, status, match_details)
  VALUES (u[2], u[3], 'scheduled', jsonb_build_object('match_type', 'blitz', 'lobby_id', v_l))
  RETURNING id INTO v_ml;

  PERFORM set_config('qt.t', v_t::text, true);
  PERFORM set_config('qt.t2', v_t2::text, true);
  PERFORM set_config('qt.l', v_l::text, true);
  PERFORM set_config('qt.m1', v_m1::text, true);
  PERFORM set_config('qt.m2', v_m2::text, true);
  PERFORM set_config('qt.m4', v_m4::text, true);
  PERFORM set_config('qt.m5', v_m5::text, true);
  PERFORM set_config('qt.mx', v_mx::text, true);
  PERFORM set_config('qt.ml', v_ml::text, true);
END $$;

-- Pagalbinė: tikėtis RLS atmetimo (42501) arba teisių klaidos.
CREATE OR REPLACE FUNCTION pg_temp.expect_denied(p_sql text, p_label text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN insufficient_privilege THEN
    RETURN;
  END;
  RAISE EXCEPTION 'FAIL: % — turėjo būti atmesta', p_label;
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_denied(text, text) TO anon, authenticated;

-- ---- 0. Struktūra -----------------------------------------------------------
DO $$
BEGIN
  IF (SELECT count(*) FROM pg_proc WHERE proname = 'is_tournament_owner'
        AND pronamespace = 'public'::regnamespace) <> 1 THEN
    RAISE EXCEPTION 'FAIL: turi likti viena is_tournament_owner versija';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'matches'
             AND (cmd = 'ALL' OR 'anon' = ANY(roles) OR 'public' = ANY(roles))) THEN
    RAISE EXCEPTION 'FAIL: matches vis dar turi ALL/public/anon politikų';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'tournaments'
             AND policyname = 'tournaments_select_temp') THEN
    RAISE EXCEPTION 'FAIL: tournaments_select_temp liko';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND tablename = 'tournament_participants'
             AND cmd = 'INSERT' AND (with_check = 'true' OR 'public' = ANY(roles))) THEN
    RAISE EXCEPTION 'FAIL: tournament_participants INSERT vis dar atviras';
  END IF;
END $$;

-- ---- 1. anon ----------------------------------------------------------------
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);
SET LOCAL ROLE anon;
DO $$
DECLARE n int;
BEGIN
  BEGIN
    SELECT count(*) INTO n FROM public.matches;
    IF n <> 0 THEN RAISE EXCEPTION 'FAIL: anon mato % mačų', n; END IF;
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.matches (player1_id, player2_id, status) VALUES (%L, %L, ''scheduled'')',
    current_setting('qt.b'), current_setting('qt.c')), 'anon INSERT matches');
  BEGIN
    UPDATE public.matches SET status = 'cancelled' WHERE id = current_setting('qt.m1')::uuid;
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n <> 0 THEN RAISE EXCEPTION 'FAIL: anon UPDATE paveikė % eil.', n; END IF;
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    DELETE FROM public.matches WHERE id = current_setting('qt.m1')::uuid;
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n <> 0 THEN RAISE EXCEPTION 'FAIL: anon DELETE paveikė % eil.', n; END IF;
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.tournament_participants (tournament_id, user_id) VALUES (%L, %L)',
    current_setting('qt.t'), current_setting('qt.d')), 'anon INSERT tournament_participants');
END $$;
RESET ROLE;

-- ---- 2. B (dalyvis / žaidėjas) ---------------------------------------------
SELECT set_config('request.jwt.claims', json_build_object('sub', current_setting('qt.b'), 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE n int; v_status text;
BEGIN
  SELECT count(*) INTO n FROM public.matches WHERE id = current_setting('qt.m1')::uuid;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL: B nemato mačo'; END IF;

  -- atviro skelbimo prisijungimas (open_matches_screen / feed_service)
  INSERT INTO public.matches (player1_id, player2_id, status)
  VALUES (current_setting('qt.c')::uuid, current_setting('qt.b')::uuid, 'scheduled');
  -- ladder iššūkis savo turnyre
  INSERT INTO public.matches (tournament_id, player1_id, player2_id, status, stage, round, match_num)
  VALUES (current_setting('qt.t')::uuid, current_setting('qt.b')::uuid, current_setting('qt.c')::uuid, 'pending', 'ladder', 0, 0);
  -- žaidėjas negali pats kurti Blitz lobby mačo
  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.matches (player1_id, player2_id, status, match_details) VALUES (%L, %L, ''scheduled'', %L::jsonb)',
    current_setting('qt.b'), current_setting('qt.c'),
    json_build_object('match_type', 'blitz', 'lobby_id', current_setting('qt.l'))::text),
    'B INSERT lobby mačo');

  -- rezultato įvedimas savo mače (home_screen._submitScore)
  UPDATE public.matches SET status = 'played_waiting', score_p1 = '6', score_p2 = '3',
         winner_id = current_setting('qt.b')::uuid
   WHERE id = current_setting('qt.mx')::uuid;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL: B neįvedė rezultato savo mače'; END IF;
  -- lobby mačo žaidėjas gali įvesti rezultatą
  UPDATE public.matches SET score_p1 = '1' WHERE id = current_setting('qt.ml')::uuid;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL: B neatnaujino savo lobby mačo'; END IF;

  -- braketo laimėtojo perkėlimas į kito raundo mačą (moveWinnerToNextRound)
  UPDATE public.matches SET player1_id = current_setting('qt.b')::uuid
   WHERE id = current_setting('qt.m2')::uuid;
  SELECT player1_id::text INTO v_status FROM public.matches WHERE id = current_setting('qt.m2')::uuid;
  IF v_status IS DISTINCT FROM current_setting('qt.b') THEN
    RAISE EXCEPTION 'FAIL: B nepavyko perkelti laimėtojo į kitą raundą';
  END IF;

  -- trinti turnyro mačo negali
  DELETE FROM public.matches WHERE id = current_setting('qt.m1')::uuid;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'FAIL: B ištrynė turnyro mačą'; END IF;

  IF public.can_manage_tournament(current_setting('qt.t')::uuid) THEN
    RAISE EXCEPTION 'FAIL: B valdo svetimą turnyrą';
  END IF;

  -- tiesioginė registracija (apeinant RPC) neleidžiama
  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.tournament_participants (tournament_id, user_id) VALUES (%L, %L)',
    current_setting('qt.t2'), current_setting('qt.b')), 'B tiesioginė registracija');
END $$;
RESET ROLE;

-- ---- 3. D (pašalinis) -------------------------------------------------------
SELECT set_config('request.jwt.claims', json_build_object('sub', current_setting('qt.d'), 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE n int; r record;
BEGIN
  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.matches (player1_id, player2_id, status) VALUES (%L, %L, ''scheduled'')',
    current_setting('qt.b'), current_setting('qt.c')), 'D INSERT svetimo mačo');
  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.matches (tournament_id, player1_id, player2_id, status) VALUES (%L, %L, %L, ''pending'')',
    current_setting('qt.t'), current_setting('qt.d'), current_setting('qt.b')), 'D INSERT į turnyrą, kuriame nedalyvauja');

  -- užbaigto svetimo mačo keisti negali
  UPDATE public.matches SET winner_id = current_setting('qt.d')::uuid, status = 'completed'
   WHERE id = current_setting('qt.m1')::uuid;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'FAIL: D pakeitė užbaigtą svetimą mačą'; END IF;
  -- svetimo draugiško mačo taip pat
  UPDATE public.matches SET status = 'cancelled' WHERE id = current_setting('qt.ml')::uuid;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'FAIL: D pakeitė svetimą lobby mačą'; END IF;

  -- nežaistas turnyro mačas: leidžiama tik teisėtai užpildyti tuščią vietą
  UPDATE public.matches
     SET player2_id = current_setting('qt.d')::uuid,
         winner_id = current_setting('qt.d')::uuid,
         score_p1 = '9', status = 'completed'
   WHERE id = current_setting('qt.m2')::uuid;
  SELECT * INTO r FROM public.matches WHERE id = current_setting('qt.m2')::uuid;
  IF r.player2_id IS NOT NULL OR r.winner_id IS NOT NULL OR r.score_p1 IS NOT NULL
     OR r.status <> 'pending' THEN
    RAISE EXCEPTION 'FAIL: D pakeitė braketo mačą: p2=% w=% s=% st=%', r.player2_id, r.winner_id, r.score_p1, r.status;
  END IF;
  IF r.player1_id::text IS DISTINCT FROM current_setting('qt.b') THEN
    RAISE EXCEPTION 'FAIL: B perkėlimas dingo';
  END IF;

  -- pending -> active po numatyto laiko + 15 min (processForTournament)
  UPDATE public.matches SET status = 'active'
   WHERE id IN (current_setting('qt.m4')::uuid, current_setting('qt.m5')::uuid)
     AND status = 'pending';
  SELECT status INTO r FROM public.matches WHERE id = current_setting('qt.m4')::uuid;
  IF r.status <> 'active' THEN RAISE EXCEPTION 'FAIL: pradelstas mačas neaktyvuotas'; END IF;
  SELECT status INTO r FROM public.matches WHERE id = current_setting('qt.m5')::uuid;
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'FAIL: būsimas mačas aktyvuotas per anksti'; END IF;

  DELETE FROM public.matches WHERE id = current_setting('qt.m2')::uuid;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'FAIL: D ištrynė mačą'; END IF;

  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.tournament_participants (tournament_id, user_id) VALUES (%L, %L)',
    current_setting('qt.t'), current_setting('qt.d')), 'D tiesioginė savęs registracija');
  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.tournament_participants (tournament_id, user_id) VALUES (%L, %L)',
    current_setting('qt.t'), current_setting('qt.e')), 'D registruoja kitą');

  -- juodraštis (standalone draft) nematomas
  SELECT count(*) INTO n FROM public.tournaments WHERE id = current_setting('qt.t2')::uuid;
  IF n <> 0 THEN RAISE EXCEPTION 'FAIL: D mato svetimą juodraštį'; END IF;
  SELECT count(*) INTO n FROM public.tournaments WHERE id = current_setting('qt.t')::uuid;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL: D nemato atviro turnyro'; END IF;

  IF public.can_manage_tournament(current_setting('qt.t')::uuid) THEN
    RAISE EXCEPTION 'FAIL: D valdo turnyrą';
  END IF;
END $$;
RESET ROLE;

-- ---- 4. O (turnyro savininkas) ----------------------------------------------
SELECT set_config('request.jwt.claims', json_build_object('sub', current_setting('qt.o'), 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE n int; v_id uuid;
BEGIN
  IF NOT public.can_manage_tournament(current_setting('qt.t')::uuid) THEN
    RAISE EXCEPTION 'FAIL: savininkas nevaldo turnyro (can_manage_tournament)';
  END IF;
  -- vienparametris kvietimas nebelūžta (pereina į (uuid, uuid DEFAULT auth.uid()))
  IF NOT public.is_tournament_owner(current_setting('qt.t')::uuid) THEN
    RAISE EXCEPTION 'FAIL: is_tournament_owner(uuid)';
  END IF;

  -- tournament_engine: generuoja mačus tarp kitų žaidėjų
  INSERT INTO public.matches (tournament_id, stage, round, match_num, player1_id, player2_id, status)
  VALUES (current_setting('qt.t')::uuid, 'S2', 1, 1, current_setting('qt.b')::uuid, current_setting('qt.c')::uuid, 'pending')
  RETURNING id INTO v_id;
  UPDATE public.matches SET player2_id = current_setting('qt.e')::uuid, status = 'pending' WHERE id = v_id;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL: savininkas neatnaujino mačo (adminSwap)'; END IF;
  UPDATE public.matches SET winner_id = current_setting('qt.b')::uuid, status = 'completed'
   WHERE id = current_setting('qt.m1')::uuid;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL: savininkas neatnaujino užbaigto mačo'; END IF;
  DELETE FROM public.matches WHERE tournament_id = current_setting('qt.t')::uuid AND stage = 'S2';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL: savininkas neištrynė etapo mačų'; END IF;

  -- savininkas gali pridėti dalyvį tiesiogiai
  INSERT INTO public.tournament_participants (tournament_id, user_id, status)
  VALUES (current_setting('qt.t')::uuid, current_setting('qt.d')::uuid, 'confirmed');

  SELECT count(*) INTO n FROM public.tournaments WHERE id = current_setting('qt.t2')::uuid;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL: savininkas nemato savo juodraščio'; END IF;

  -- svetimo lobby mačo kurti negali
  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.matches (player1_id, player2_id, status, match_details) VALUES (%L, %L, ''scheduled'', %L::jsonb)',
    current_setting('qt.b'), current_setting('qt.c'),
    json_build_object('match_type', 'blitz', 'lobby_id', current_setting('qt.l'))::text),
    'O INSERT svetimo lobby mačo');
END $$;
RESET ROLE;

-- ---- 5. H (Blitz lobby šeimininkas, pats nežaidžia) -------------------------
SELECT set_config('request.jwt.claims', json_build_object('sub', current_setting('qt.h'), 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE n int;
BEGIN
  -- generateMatches: 1v1 ir komandinis mačas
  INSERT INTO public.matches (player1_id, player2_id, status, round, match_num, bracket_type, match_details)
  VALUES (current_setting('qt.b')::uuid, current_setting('qt.c')::uuid, 'scheduled', 1, 1, 'main',
          jsonb_build_object('match_type', 'blitz', 'lobby_id', current_setting('qt.l')));
  INSERT INTO public.matches (player1_id, player2_id, status, match_details)
  VALUES (current_setting('qt.b')::uuid, current_setting('qt.c')::uuid, 'scheduled',
          jsonb_build_object('match_type', 'blitz', 'lobby_id', current_setting('qt.l'),
                             'team1_players', jsonb_build_array(current_setting('qt.b'), current_setting('qt.e')),
                             'team2_players', jsonb_build_array(current_setting('qt.c'))));
  -- šeimininkas įveda rezultatą (submitBlitzMatchResult)
  UPDATE public.matches SET status = 'completed', winner_id = current_setting('qt.c')::uuid,
         score_p1 = '0', score_p2 = '2'
   WHERE id = current_setting('qt.ml')::uuid;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL: šeimininkas neįvedė lobby mačo rezultato'; END IF;
  -- turnyro mačo trinti negali
  DELETE FROM public.matches WHERE id = current_setting('qt.m1')::uuid;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'FAIL: šeimininkas ištrynė turnyro mačą'; END IF;
END $$;
RESET ROLE;

-- ---- 6. Komandos žaidėjas (E, ne player1/player2) ---------------------------
SELECT set_config('request.jwt.claims', json_build_object('sub', current_setting('qt.e'), 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE n int;
BEGIN
  UPDATE public.matches SET score_p1 = '2'
   WHERE match_details ->> 'lobby_id' = current_setting('qt.l')
     AND match_details -> 'team1_players' ? current_setting('qt.e');
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL: komandos žaidėjas neįvedė rezultato (n=%)', n; END IF;

  -- registracija per RPC veikia
  IF (public.register_for_tournament(current_setting('qt.t')::uuid) ->> 'success')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'FAIL: register_for_tournament: %', public.register_for_tournament(current_setting('qt.t')::uuid);
  END IF;
END $$;
RESET ROLE;

-- ---- 7. Super admin: botai į turnyrą ----------------------------------------
SELECT set_config('request.jwt.claims',
  json_build_object('sub', NULLIF(current_setting('qt.s'), ''), 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE v jsonb;
BEGIN
  IF current_setting('qt.s') = '' THEN
    RAISE NOTICE 'SKIP: super admin nerastas';
    RETURN;
  END IF;
  v := public.join_bots_to_tournament(current_setting('qt.t')::uuid, 2);
  IF (v ->> 'success')::boolean IS NOT TRUE THEN
    RAISE EXCEPTION 'FAIL: join_bots_to_tournament: %', v;
  END IF;
  -- super admin gali trinti turnyro mačą
  DELETE FROM public.matches WHERE id = current_setting('qt.m5')::uuid;
END $$;
RESET ROLE;

DO $$ BEGIN RAISE EXCEPTION 'ALL_TESTS_PASSED'; END $$;
