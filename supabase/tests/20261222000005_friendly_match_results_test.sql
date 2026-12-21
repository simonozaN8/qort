-- =============================================================================
-- Testai migracijai 20261222000005_friendly_match_results.sql.
--
-- NIEKO NEIŠSAUGO: paleidžiama vienoje transakcijoje kartu su migracija ir
-- baigiama priverstine klaida 'ALL_TESTS_PASSED' (tada viskas atšaukiama).
-- Bet koks kitas klaidos tekstas = testas nepraėjo (FAIL: ...).
--
-- Paleidimas (iš projekto šaknies):
--   supabase/tests/run_friendly_match_results_test.sh
-- =============================================================================

-- ---- Fiktyvūs duomenys (postgres) -------------------------------------------
DO $$
DECLARE
  u uuid[];
  v_t uuid; v_l uuid; v_n uuid;
  v_fm1 uuid; v_fm2 uuid; v_fm3 uuid; v_fm4 uuid; v_fm5 uuid; v_fm6 uuid; v_fm7 uuid;
  v_tm uuid; v_tm2 uuid; v_ml uuid;
BEGIN
  SELECT array_agg(id ORDER BY created_at NULLS LAST, id) INTO u FROM (
    SELECT p.id, p.created_at FROM public.profiles p
    JOIN auth.users au ON au.id = p.id
    WHERE COALESCE(p.is_super_admin, false) = false
      AND COALESCE(p.is_admin, false) = false
      AND lower(COALESCE(p.role, '')) NOT IN ('admin', 'superadmin')
      AND COALESCE(p.is_test_bot, false) = false
    ORDER BY p.created_at NULLS LAST, p.id
    LIMIT 5
  ) x;
  IF COALESCE(array_length(u, 1), 0) < 5 THEN
    RAISE EXCEPTION 'SETUP: reikia 5 eilinių naudotojų, rasta %', COALESCE(array_length(u, 1), 0);
  END IF;

  -- A, B = draugiško mačo žaidėjai, C = kitas žaidėjas, O = turnyro savininkas, H = lobby host
  PERFORM set_config('qt.a', u[1]::text, true);
  PERFORM set_config('qt.b', u[2]::text, true);
  PERFORM set_config('qt.c', u[3]::text, true);
  PERFORM set_config('qt.o', u[4]::text, true);
  PERFORM set_config('qt.h', u[5]::text, true);

  INSERT INTO public.open_matches (creator_id, sport, level, match_date, location, status, format)
  VALUES (u[1], 'tennis', 3, now() + interval '1 day', 'FM TEST', 'open', '1v1')
  RETURNING id INTO v_n;

  -- Draugiški mačai
  INSERT INTO public.matches (player1_id, player2_id, status, match_date)
  VALUES (u[1], u[2], 'scheduled', now() - interval '2 hours') RETURNING id INTO v_fm1;
  INSERT INTO public.matches (player1_id, player2_id, status, winner_id, score_p1, score_p2, completed_at)
  VALUES (u[1], u[2], 'completed', u[2], '3', '6', now()) RETURNING id INTO v_fm2;
  INSERT INTO public.matches (player1_id, player2_id, status, winner_id, score_p1, score_p2, submitter_id, submitted_at)
  VALUES (u[1], u[2], 'played_waiting', u[1], '6', '2', u[1], now() - interval '25 hours') RETURNING id INTO v_fm3;
  INSERT INTO public.matches (player1_id, player2_id, status, winner_id, score_p1, score_p2, submitter_id, submitted_at)
  VALUES (u[1], u[2], 'played_waiting', u[1], '6', '2', u[1], now() - interval '1 hour') RETURNING id INTO v_fm4;
  INSERT INTO public.matches (player1_id, player2_id, status, proposed_date, proposed_location, proposer_id, is_proposal_active)
  VALUES (u[1], u[2], 'pending', now() + interval '2 days', 'Kortas', u[1], true) RETURNING id INTO v_fm5;
  INSERT INTO public.matches (player1_id, player2_id, status, winner_id, score_p1, score_p2, submitter_id, submitted_at)
  VALUES (u[1], u[2], 'played_waiting', u[2], '2', '6', u[2], now() - interval '2 hours') RETURNING id INTO v_fm6;
  INSERT INTO public.matches (player1_id, player2_id, status, winner_id, score_p1, score_p2, submitter_id, submitted_at)
  VALUES (u[1], u[2], 'played_waiting', u[2], '2', '10', u[2], now() - interval '25 hours') RETURNING id INTO v_fm7;

  -- Turnyras ir jo mačai
  INSERT INTO public.tournaments (name, sport, owner_id, status, start_date, end_date, max_participants, min_xp, entry_fee)
  VALUES ('FM TEST T', 'tennis', u[4], 'open', now() + interval '7 days', now() + interval '8 days', 32, 0, 0)
  RETURNING id INTO v_t;
  INSERT INTO public.tournament_participants (tournament_id, user_id, status)
  VALUES (v_t, u[2], 'confirmed'), (v_t, u[3], 'confirmed');
  INSERT INTO public.matches (tournament_id, stage, round, match_num, player1_id, player2_id, status)
  VALUES (v_t, 'S1', 1, 1, u[2], u[3], 'active') RETURNING id INTO v_tm;
  INSERT INTO public.matches (tournament_id, stage, round, match_num, player1_id, player2_id, status, winner_id, score_p1, score_p2, match_details)
  VALUES (v_t, 'S1', 1, 2, u[2], u[3], 'played_waiting', u[2], '6', '1',
          jsonb_build_object('score_entered_at', to_char((now() - interval '2 hours') AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')))
  RETURNING id INTO v_tm2;

  -- Blitz lobby
  INSERT INTO public.blitz_lobbies (host_id, sport, format, expires_at, status)
  VALUES (u[5], 'tennis', '1v1', now() + interval '1 day', 'in_progress') RETURNING id INTO v_l;
  INSERT INTO public.matches (player1_id, player2_id, status, match_details)
  VALUES (u[2], u[3], 'scheduled', jsonb_build_object('match_type', 'blitz', 'lobby_id', v_l))
  RETURNING id INTO v_ml;

  PERFORM set_config('qt.n', v_n::text, true);
  PERFORM set_config('qt.t', v_t::text, true);
  PERFORM set_config('qt.l', v_l::text, true);
  PERFORM set_config('qt.fm1', v_fm1::text, true);
  PERFORM set_config('qt.fm2', v_fm2::text, true);
  PERFORM set_config('qt.fm3', v_fm3::text, true);
  PERFORM set_config('qt.fm4', v_fm4::text, true);
  PERFORM set_config('qt.fm5', v_fm5::text, true);
  PERFORM set_config('qt.fm6', v_fm6::text, true);
  PERFORM set_config('qt.fm7', v_fm7::text, true);
  PERFORM set_config('qt.tm', v_tm::text, true);
  PERFORM set_config('qt.tm2', v_tm2::text, true);
  PERFORM set_config('qt.ml', v_ml::text, true);
END $$;

-- Pagalbinė: tikėtis RLS atmetimo / trigerio klaidos (42501).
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
-- Pagalbinė: tikėtis bet kokios klaidos (RPC atmetimai).
CREATE OR REPLACE FUNCTION pg_temp.expect_error(p_sql text, p_label text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    RETURN;
  END;
  RAISE EXCEPTION 'FAIL: % — turėjo būti klaida', p_label;
END $$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_denied(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION pg_temp.expect_error(text, text) TO authenticated;

-- ---- 1. A: vienašališkos pergalės nebeįmanomos ------------------------------
SELECT set_config('request.jwt.claims', json_build_object('sub', current_setting('qt.a'), 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE r public.matches;
BEGIN
  -- netikro laimėto mačo įterpimas (pagrindinė spraga)
  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.matches (player1_id, player2_id, status, winner_id, score_p1, score_p2) VALUES (%L, %L, ''completed'', %L, ''6'', ''0'')',
    current_setting('qt.a'), current_setting('qt.c'), current_setting('qt.a')), 'A INSERT completed draugiško mačo');
  -- net ir nežaisto draugiško mačo tiesiogiai įterpti nebegalima
  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.matches (player1_id, player2_id, status) VALUES (%L, %L, ''scheduled'')',
    current_setting('qt.c'), current_setting('qt.a')), 'A INSERT scheduled draugiško mačo');

  -- savo mače vienašališkai completed
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET status = ''completed'', winner_id = %L, score_p1 = ''6'', score_p2 = ''0'' WHERE id = %L',
    current_setting('qt.a'), current_setting('qt.fm1')), 'A UPDATE scheduled → completed');
  -- laimėtojo keitimas be pateikimo
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET winner_id = %L WHERE id = %L',
    current_setting('qt.a'), current_setting('qt.fm1')), 'A UPDATE winner_id be played_waiting');
  -- ginčo statuso tiesiogiai nustatyti negalima
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET status = ''disputed'' WHERE id = %L', current_setting('qt.fm1')), 'A UPDATE → disputed');
  -- varžovo keitimas
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET player2_id = %L WHERE id = %L',
    current_setting('qt.c'), current_setting('qt.fm1')), 'A keičia varžovą');
  -- perkelti į lobby
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET match_details = %L::jsonb WHERE id = %L',
    json_build_object('lobby_id', current_setting('qt.l'))::text, current_setting('qt.fm1')), 'A prideda lobby_id');
  -- laimėtojas neatitinka rezultato
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET status = ''played_waiting'', winner_id = %L, score_p1 = ''2'', score_p2 = ''6'' WHERE id = %L',
    current_setting('qt.a'), current_setting('qt.fm1')), 'A played_waiting su neatitinkančiu laimėtoju');
  -- pašalinis laimėtojas
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET status = ''played_waiting'', winner_id = %L, score_p1 = ''6'', score_p2 = ''2'' WHERE id = %L',
    current_setting('qt.c'), current_setting('qt.fm1')), 'A played_waiting su pašaliniu laimėtoju');

  -- teisėtas rezultato pateikimas (home_screen._submitScore), entered_by klastojimas ignoruojamas
  UPDATE public.matches SET status = 'played_waiting', score_p1 = '6', score_p2 = '3',
         winner_id = current_setting('qt.a')::uuid,
         match_details = jsonb_build_object('entered_by', current_setting('qt.b'),
                                            'score_str', '6-3',
                                            'score_entered_at', '2020-01-01T00:00:00Z')
   WHERE id = current_setting('qt.fm1')::uuid;
  SELECT * INTO r FROM public.matches WHERE id = current_setting('qt.fm1')::uuid;
  IF r.status <> 'played_waiting' OR r.submitter_id IS DISTINCT FROM current_setting('qt.a')::uuid
     OR r.match_details ->> 'entered_by' IS DISTINCT FROM current_setting('qt.a')
     OR r.submitted_at < now() - interval '1 minute'
     OR (r.match_details ->> 'score_entered_at')::timestamptz < now() - interval '1 minute'
     OR r.match_details ->> 'score_str' IS DISTINCT FROM '6-3' THEN
    RAISE EXCEPTION 'FAIL: rezultato pateikimas neteisingas: %', row_to_json(r);
  END IF;

  -- pats pateikėjas iš karto patvirtinti negali
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET status = ''completed'', winner_id = %L, completed_at = now() WHERE id = %L',
    current_setting('qt.a'), current_setting('qt.fm1')), 'A patvirtina savo rezultatą');

  -- pateikėjas po 24 val. gali užbaigti (auto-confirm)
  UPDATE public.matches SET status = 'completed', winner_id = current_setting('qt.a')::uuid, completed_at = now()
   WHERE id = current_setting('qt.fm3')::uuid;
  SELECT * INTO r FROM public.matches WHERE id = current_setting('qt.fm3')::uuid;
  IF r.status <> 'completed' OR r.completed_at IS NULL THEN
    RAISE EXCEPTION 'FAIL: pateikėjas po 24 val. neužbaigė mačo';
  END IF;
  -- po 1 val. — dar ne
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET status = ''completed'' WHERE id = %L', current_setting('qt.fm4')), 'A užbaigia po 1 val.');

  -- užbaigto mačo rezultato keisti nebegalima
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET winner_id = %L WHERE id = %L',
    current_setting('qt.a'), current_setting('qt.fm2')), 'A keičia užbaigto mačo laimėtoją');
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET status = ''played_waiting'', winner_id = %L, score_p1 = ''6'', score_p2 = ''3'' WHERE id = %L',
    current_setting('qt.a'), current_setting('qt.fm2')), 'A pateikia naują rezultatą užbaigtam mačui');
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET status = ''pending'' WHERE id = %L', current_setting('qt.fm2')), 'A atidaro užbaigtą mačą');

  -- prisijungti prie savo skelbimo negalima
  PERFORM pg_temp.expect_error(format('SELECT public.join_open_match(%L)', current_setting('qt.n')), 'A join savo skelbimo');

  -- nuo A pusės pateikto rezultato ginčyti... A gali (dalyvis) — tikrinama su B žemiau
  -- auto_complete_stale_matches eiliniam neprieinama
  PERFORM pg_temp.expect_denied('SELECT public.auto_complete_stale_matches()', 'A kviečia auto_complete_stale_matches');
END $$;
RESET ROLE;

-- ---- 2. B: patvirtinimas, prisijungimas, ginčas, turnyras, lobby ----------
SELECT set_config('request.jwt.claims', json_build_object('sub', current_setting('qt.b'), 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE r public.matches; v_mid uuid; v_st text; n int;
BEGIN
  -- varžovas negali patvirtinti kitokio rezultato
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET status = ''completed'', winner_id = %L, score_p1 = ''3'', score_p2 = ''6'' WHERE id = %L',
    current_setting('qt.b'), current_setting('qt.fm1')), 'B patvirtina pakeistą rezultatą');

  -- varžovas patvirtina (TournamentEngine.finalizeMatchAndAdvance payload)
  UPDATE public.matches SET status = 'completed', winner_id = current_setting('qt.a')::uuid,
         completed_at = now(), dispute_reason = NULL, dispute_created_at = NULL, dispute_by_user_id = NULL,
         match_details = jsonb_build_object('completion_note', 'Confirmed by opponent', 'score_str', '0-6')
   WHERE id = current_setting('qt.fm1')::uuid;
  SELECT * INTO r FROM public.matches WHERE id = current_setting('qt.fm1')::uuid;
  IF r.status <> 'completed' OR r.winner_id IS DISTINCT FROM current_setting('qt.a')::uuid
     OR r.completed_at IS NULL
     OR r.match_details ->> 'score_str' IS DISTINCT FROM '6-3'
     OR r.match_details ->> 'completion_note' IS DISTINCT FROM 'Confirmed by opponent' THEN
    RAISE EXCEPTION 'FAIL: varžovo patvirtinimas neteisingas: %', row_to_json(r);
  END IF;

  -- kontrpasiūlymas: B pateikia kitokį rezultatą A pateiktam mačui → B tampa pateikėju
  UPDATE public.matches SET status = 'played_waiting', winner_id = current_setting('qt.b')::uuid,
         score_p1 = '2', score_p2 = '6'
   WHERE id = current_setting('qt.fm4')::uuid;
  SELECT * INTO r FROM public.matches WHERE id = current_setting('qt.fm4')::uuid;
  IF r.submitter_id IS DISTINCT FROM current_setting('qt.b')::uuid OR r.submitted_at < now() - interval '1 minute' THEN
    RAISE EXCEPTION 'FAIL: kontrpasiūlymas nepakeitė pateikėjo';
  END IF;
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET status = ''completed'' WHERE id = %L', current_setting('qt.fm4')), 'B patvirtina savo kontrpasiūlymą');

  -- ginčas draugiškame mače (B ginčija A pateiktą fm6? fm6 pateikė B) — ginčija fm4 A pusė žemiau;
  -- čia B ginčija fm7 (pateikė pats B — leidžiama, dalyvis)
  PERFORM public.submit_match_dispute(current_setting('qt.fm6')::uuid, 'Rezultatas įvestas neteisingai, žaidėme kitaip');
  SELECT * INTO r FROM public.matches WHERE id = current_setting('qt.fm6')::uuid;
  IF r.status <> 'disputed' OR r.dispute_by_user_id IS DISTINCT FROM current_setting('qt.b')::uuid THEN
    RAISE EXCEPTION 'FAIL: draugiško mačo ginčas neužfiksuotas';
  END IF;
  PERFORM pg_temp.expect_denied(format(
    'UPDATE public.matches SET status = ''completed'' WHERE id = %L', current_setting('qt.fm6')), 'B užbaigia ginčijamą mačą');
  -- nežaisto mačo ginčyti negalima
  PERFORM pg_temp.expect_error(format(
    'SELECT public.submit_match_dispute(%L, ''Per trumpas? ne, pakankamai ilgas'')', current_setting('qt.fm5')), 'B ginčija nežaistą mačą');

  -- laiko pasiūlymo priėmimas (home_screen._acceptTimeProposal)
  UPDATE public.matches SET match_date = now() + interval '2 days', location = 'Kortas',
         is_proposal_active = false, proposed_date = NULL, status = 'active'
   WHERE id = current_setting('qt.fm5')::uuid;
  SELECT status INTO v_st FROM public.matches WHERE id = current_setting('qt.fm5')::uuid;
  IF v_st <> 'active' THEN RAISE EXCEPTION 'FAIL: laiko pasiūlymo priėmimas neveikia'; END IF;
  -- pratęsimas (home_screen._extendMatch)
  UPDATE public.matches SET scheduled_time = NULL, match_date = NULL, status = 'pending'
   WHERE id = current_setting('qt.fm5')::uuid;
  SELECT status INTO v_st FROM public.matches WHERE id = current_setting('qt.fm5')::uuid;
  IF v_st <> 'pending' THEN RAISE EXCEPTION 'FAIL: pratęsimas neveikia'; END IF;

  -- prisijungimas prie atviro skelbimo
  v_mid := public.join_open_match(current_setting('qt.n')::uuid);
  SELECT * INTO r FROM public.matches WHERE id = v_mid;
  IF r.player1_id IS DISTINCT FROM current_setting('qt.a')::uuid
     OR r.player2_id IS DISTINCT FROM current_setting('qt.b')::uuid
     OR r.status <> 'scheduled' OR r.winner_id IS NOT NULL OR r.tournament_id IS NOT NULL THEN
    RAISE EXCEPTION 'FAIL: join_open_match sukūrė netinkamą mačą: %', row_to_json(r);
  END IF;
  SELECT status INTO v_st FROM public.open_matches WHERE id = current_setting('qt.n')::uuid;
  IF v_st <> 'closed' THEN RAISE EXCEPTION 'FAIL: skelbimas neuždarytas'; END IF;
  PERFORM pg_temp.expect_error(format('SELECT public.join_open_match(%L)', current_setting('qt.n')), 'B join uždaryto skelbimo');
  -- XP už prisijungimą veikia su RPC sukurtu maču
  IF public.claim_open_match_join_xp(current_setting('qt.n')::uuid) IS NULL THEN
    RAISE EXCEPTION 'FAIL: claim_open_match_join_xp';
  END IF;

  -- ladder iššūkis turnyre (ladder_tab) — leidžiamas, bet tik nežaistas
  INSERT INTO public.matches (tournament_id, player1_id, player2_id, status, stage, round, match_num, score_p1, score_p2, match_details)
  VALUES (current_setting('qt.t')::uuid, current_setting('qt.b')::uuid, current_setting('qt.c')::uuid,
          'pending', 'ladder', 0, 0, '0', '0', '{"note":"test"}'::jsonb);
  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.matches (tournament_id, player1_id, player2_id, status, winner_id, stage) VALUES (%L, %L, %L, ''completed'', %L, ''ladder'')',
    current_setting('qt.t'), current_setting('qt.b'), current_setting('qt.c'), current_setting('qt.b')), 'B INSERT completed ladder');

  -- turnyro mačo elgsena nepakitusi: žaidėjas įveda ir (kol kas) užbaigia
  UPDATE public.matches SET status = 'played_waiting', score_p1 = '6', score_p2 = '2', winner_id = current_setting('qt.b')::uuid
   WHERE id = current_setting('qt.tm')::uuid;
  UPDATE public.matches SET status = 'completed', completed_at = now()
   WHERE id = current_setting('qt.tm')::uuid;
  SELECT status INTO v_st FROM public.matches WHERE id = current_setting('qt.tm')::uuid;
  IF v_st <> 'completed' THEN RAISE EXCEPTION 'FAIL: turnyro mačo srautas pakito'; END IF;

  -- Blitz lobby mačo elgsena nepakitusi: žaidėjas įveda rezultatą
  UPDATE public.matches SET score_p1 = '1', status = 'completed', winner_id = current_setting('qt.b')::uuid
   WHERE id = current_setting('qt.ml')::uuid;
  GET DIAGNOSTICS n = ROW_COUNT;
  SELECT status INTO v_st FROM public.matches WHERE id = current_setting('qt.ml')::uuid;
  IF n <> 1 OR v_st <> 'completed' THEN RAISE EXCEPTION 'FAIL: lobby mačo srautas pakito'; END IF;
  -- žaidėjas vis dar negali pats kurti lobby mačo
  PERFORM pg_temp.expect_denied(format(
    'INSERT INTO public.matches (player1_id, player2_id, status, match_details) VALUES (%L, %L, ''scheduled'', %L::jsonb)',
    current_setting('qt.b'), current_setting('qt.c'),
    json_build_object('match_type', 'blitz', 'lobby_id', current_setting('qt.l'))::text), 'B INSERT lobby mačo');
END $$;
RESET ROLE;

-- ---- 3. A ginčija B kontrpasiūlymą ------------------------------------------
SELECT set_config('request.jwt.claims', json_build_object('sub', current_setting('qt.a'), 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE v_st text;
BEGIN
  PERFORM public.submit_match_dispute(current_setting('qt.fm4')::uuid, 'Nesutinku su varžovo įvestu rezultatu');
  SELECT status INTO v_st FROM public.matches WHERE id = current_setting('qt.fm4')::uuid;
  IF v_st <> 'disputed' THEN RAISE EXCEPTION 'FAIL: A ginčas neužfiksuotas'; END IF;
END $$;
RESET ROLE;

-- ---- 4. C (pašalinis) -------------------------------------------------------
SELECT set_config('request.jwt.claims', json_build_object('sub', current_setting('qt.c'), 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE n int;
BEGIN
  UPDATE public.matches SET status = 'completed', winner_id = current_setting('qt.c')::uuid
   WHERE id = current_setting('qt.fm7')::uuid;
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'FAIL: pašalinis pakeitė draugišką mačą'; END IF;
  PERFORM pg_temp.expect_error(format(
    'SELECT public.submit_match_dispute(%L, ''Pašalinis bando ginčyti mačą'')', current_setting('qt.fm7')), 'C ginčija svetimą mačą');
END $$;
RESET ROLE;

-- ---- 5. O (turnyro savininkas) ir H (lobby host) — nepakitę -----------------
SELECT set_config('request.jwt.claims', json_build_object('sub', current_setting('qt.o'), 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  INSERT INTO public.matches (tournament_id, stage, round, match_num, player1_id, player2_id, status, winner_id)
  VALUES (current_setting('qt.t')::uuid, 'S1', 1, 9, current_setting('qt.b')::uuid, current_setting('qt.c')::uuid,
          'completed', current_setting('qt.b')::uuid);
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claims', json_build_object('sub', current_setting('qt.h'), 'role', 'authenticated')::text, true);
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  INSERT INTO public.matches (player1_id, player2_id, status, winner_id, match_details)
  VALUES (current_setting('qt.b')::uuid, current_setting('qt.c')::uuid, 'completed', current_setting('qt.b')::uuid,
          jsonb_build_object('match_type', 'blitz', 'lobby_id', current_setting('qt.l')));
END $$;
RESET ROLE;

-- ---- 6. Draugiško ginčo pranešimai adminams + cron auto-complete ------------
DO $$
DECLARE v_admins int; v_notes int; v_st text; v_w uuid;
BEGIN
  SELECT count(*) INTO v_admins FROM public.profiles p
   WHERE p.is_super_admin = true OR p.is_admin = true OR lower(COALESCE(p.role, '')) IN ('admin', 'superadmin');
  SELECT count(*) INTO v_notes FROM public.user_notifications
   WHERE type = 'match_dispute' AND payload ->> 'match_id' = current_setting('qt.fm6');
  IF v_notes <> v_admins THEN
    RAISE EXCEPTION 'FAIL: ginčo pranešimų % (adminų %)', v_notes, v_admins;
  END IF;

  PERFORM public.auto_complete_stale_matches();
  -- draugiškas, pateiktas prieš 25 val. → užbaigtas; laimėtojas pagal skaitinį rezultatą (2:10)
  SELECT status, winner_id INTO v_st, v_w FROM public.matches WHERE id = current_setting('qt.fm7')::uuid;
  IF v_st <> 'completed' OR v_w IS DISTINCT FROM current_setting('qt.b')::uuid THEN
    RAISE EXCEPTION 'FAIL: cron neužbaigė 25 val. draugiško mačo (% / %)', v_st, v_w;
  END IF;
  -- draugiškas, kurį B pateikė prieš 2 val. (fm6 dabar disputed) — liečiamas neturi būti
  SELECT status INTO v_st FROM public.matches WHERE id = current_setting('qt.fm6')::uuid;
  IF v_st <> 'disputed' THEN RAISE EXCEPTION 'FAIL: cron palietė ginčijamą mačą'; END IF;
  -- turnyro mačas, pateiktas prieš 2 val. → užbaigtas (1 val. riba)
  SELECT status INTO v_st FROM public.matches WHERE id = current_setting('qt.tm2')::uuid;
  IF v_st <> 'completed' THEN RAISE EXCEPTION 'FAIL: cron neužbaigė turnyro mačo po 1 val.'; END IF;
END $$;

-- Draugiškas played_waiting prieš 2 val. cron'as neturi užbaigti.
DO $$
DECLARE v_id uuid; v_st text;
BEGIN
  INSERT INTO public.matches (player1_id, player2_id, status, winner_id, score_p1, score_p2, submitter_id, submitted_at)
  VALUES (current_setting('qt.a')::uuid, current_setting('qt.b')::uuid, 'played_waiting',
          current_setting('qt.a')::uuid, '6', '0', current_setting('qt.a')::uuid, now() - interval '2 hours')
  RETURNING id INTO v_id;
  PERFORM public.auto_complete_stale_matches();
  SELECT status INTO v_st FROM public.matches WHERE id = v_id;
  IF v_st <> 'played_waiting' THEN RAISE EXCEPTION 'FAIL: cron užbaigė draugišką mačą po 2 val.'; END IF;
END $$;

DO $$ BEGIN RAISE EXCEPTION 'ALL_TESTS_PASSED'; END $$;
