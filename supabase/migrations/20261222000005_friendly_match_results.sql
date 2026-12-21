-- =============================================================================
-- Saugumas: draugiškų mačų rezultatai tik su varžovo patvirtinimu.
--
-- Spraga (2026-12-21): eilinis vartotojas galėjo tiesiogiai įterpti į
-- public.matches draugišką mačą su bet kuriuo player2_id, status='completed'
-- ir winner_id = auth.uid() — be varžovo sutikimo. Taip pat savo mače galėjo
-- UPDATE'u vienašališkai nustatyti completed / laimėtoją. Tai iškreipia
-- pergalių statistiką, reitingus ir pasiekimus (check_user_achievements).
--
-- „Draugiškas“ mačas = tournament_id IS NULL ir match_details->>'lobby_id'
-- IS NULL. Turnyrų (valdo organizatorius) ir Blitz lobby (valdo šeimininkas)
-- mačų elgsena nekeičiama.
--
-- Sprendimas:
--   1. join_open_match(p_notice_id) — SECURITY DEFINER RPC: draugiškas mačas
--      sukuriamas tik prisijungus prie atviro skelbimo (varžovas sutiko, nes
--      pats paskelbė). RPC kartu uždaro skelbimą (anksčiau prisijungusiojo
--      UPDATE open_matches tyliai nepaveikdavo — politika tik autoriui).
--   2. matches_insert_scoped: žaidėjas tiesiogiai gali kurti tik turnyro mačą
--      (ladder iššūkis), draugiško — nebe. Trigeris qort_guard_match_insert:
--      žaidėjo sukurtas mačas tik pending/scheduled, be laimėtojo.
--   3. qort_guard_match_update — draugiškame mače žaidėjas:
--        * rezultatą (winner_id/score_p1/score_p2) keičia tik pereidamas į
--          played_waiting; submitter_id / submitted_at / entered_by /
--          score_entered_at nustato serveris;
--        * completed — tik iš played_waiting, su tuo pačiu rezultatu, ir tik
--          varžovas (pateikėjas — po 24 val.);
--        * completed / disputed mačo statuso ir rezultato nebekeičia;
--        * žaidėjų, turnyro ir lobby nekeičia.
--   4. submit_match_dispute: draugiško mačo ginčas (played_waiting arba
--      neseniai completed) → disputed, pranešimas platformos adminams.
--   5. auto_complete_stale_matches: draugiškiems — 24 val., kitiems — 1 val.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 0. Pagalbinės
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_is_friendly_match(
  p_tournament_id uuid,
  p_details jsonb
)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT p_tournament_id IS NULL AND (p_details ->> 'lobby_id') IS NULL;
$$;

-- Kiek laiko varžovas turi patvirtinti draugiško mačo rezultatą.
CREATE OR REPLACE FUNCTION public.qort_friendly_confirm_timeout()
RETURNS interval
LANGUAGE sql
IMMUTABLE
AS $$ SELECT interval '24 hours'; $$;

-- Saugus teksto → skaičiaus vertimas (score_p1/score_p2 yra text).
CREATE OR REPLACE FUNCTION public.qort_try_int(p text)
RETURNS integer
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE WHEN btrim(p) ~ '^-?[0-9]{1,9}$' THEN btrim(p)::integer END;
$$;

GRANT EXECUTE ON FUNCTION public.qort_is_friendly_match(uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.qort_friendly_confirm_timeout() TO authenticated;
GRANT EXECUTE ON FUNCTION public.qort_try_int(text) TO authenticated;

-- -----------------------------------------------------------------------------
-- 1. join_open_match RPC
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.join_open_match(p_notice_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_notice public.open_matches%ROWTYPE;
  v_match_id uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Neprisijungęs vartotojas' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_notice FROM public.open_matches
   WHERE id = p_notice_id
   FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Skelbimas nerastas' USING ERRCODE = 'P0002';
  END IF;
  IF v_notice.creator_id IS NULL OR v_notice.creator_id = v_uid THEN
    RAISE EXCEPTION 'Negalite prisijungti prie savo paties skelbimo!'
      USING ERRCODE = '42501';
  END IF;
  IF COALESCE(v_notice.status, '') <> 'open' THEN
    RAISE EXCEPTION 'Skelbimas jau uždarytas' USING ERRCODE = '22023';
  END IF;

  UPDATE public.open_matches SET status = 'closed' WHERE id = p_notice_id;

  INSERT INTO public.matches (player1_id, player2_id, match_date, location, status, match_details)
  VALUES (
    v_notice.creator_id,
    v_uid,
    v_notice.match_date,
    v_notice.location,
    'scheduled',
    jsonb_build_object('open_match_id', v_notice.id, 'sport', v_notice.sport)
  )
  RETURNING id INTO v_match_id;

  RETURN v_match_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.join_open_match(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.join_open_match(uuid) TO authenticated;

-- -----------------------------------------------------------------------------
-- 2. INSERT: politika + trigeris
-- -----------------------------------------------------------------------------
DROP POLICY IF EXISTS matches_insert_scoped ON public.matches;
CREATE POLICY matches_insert_scoped ON public.matches
  FOR INSERT TO authenticated
  WITH CHECK (
    public.qort_caller_is_admin()
    -- turnyro savininkas (tournament_engine, admin ekranai)
    OR (tournament_id IS NOT NULL
        AND public.qort_caller_manages_tournament(tournament_id))
    -- Blitz lobby šeimininkas (visi lobby mačai kuriami jo vardu)
    OR (match_details ->> 'lobby_id' IS NOT NULL
        AND public.qort_caller_hosts_lobby(match_details ->> 'lobby_id'))
    -- žaidėjas: tik turnyro mačas (ladder iššūkis), kuriame jis dalyvauja.
    -- Draugiški mačai kuriami tik per join_open_match RPC.
    OR (match_details ->> 'lobby_id' IS NULL
        AND tournament_id IS NOT NULL
        AND (auth.uid() = player1_id
             OR auth.uid() = player2_id
             OR public.qort_jsonb_has_caller(match_details -> 'team1_players')
             OR public.qort_jsonb_has_caller(match_details -> 'team2_players'))
        AND public.qort_caller_in_tournament(tournament_id))
  );

-- Ne SECURITY DEFINER: qort_is_client_call() turi matyti tikrąjį current_user.
CREATE OR REPLACE FUNCTION public.qort_guard_match_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NOT public.qort_is_client_call()
     OR public.qort_caller_is_admin()
     OR (NEW.tournament_id IS NOT NULL
         AND public.qort_caller_manages_tournament(NEW.tournament_id))
     OR public.qort_caller_hosts_lobby(NEW.match_details ->> 'lobby_id')
  THEN
    RETURN NEW;
  END IF;

  -- Žaidėjo sukurtas mačas — tik dar nežaistas.
  IF COALESCE(NEW.status, 'pending') NOT IN ('pending', 'scheduled') THEN
    RAISE EXCEPTION 'Žaidėjas gali sukurti tik nežaistą mačą (status: %)', NEW.status
      USING ERRCODE = '42501';
  END IF;
  IF NEW.winner_id IS NOT NULL THEN
    RAISE EXCEPTION 'Žaidėjas negali sukurti mačo su laimėtoju'
      USING ERRCODE = '42501';
  END IF;

  NEW.completed_at := NULL;
  NEW.submitter_id := NULL;
  NEW.submitted_at := NULL;
  NEW.dispute_reason := NULL;
  NEW.dispute_created_at := NULL;
  NEW.dispute_by_user_id := NULL;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS qort_guard_match_insert ON public.matches;
CREATE TRIGGER qort_guard_match_insert
  BEFORE INSERT ON public.matches
  FOR EACH ROW EXECUTE FUNCTION public.qort_guard_match_insert();

-- -----------------------------------------------------------------------------
-- 3. UPDATE: draugiškų mačų taisyklės + ankstesnis siauras turnyro kelias
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_guard_friendly_match_update(
  p_old public.matches,
  p_new public.matches
)
RETURNS public.matches
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  n public.matches := p_new;
  v_result_changed boolean;
  v_submitter uuid;
  v_submitted timestamptz;
  v_s1 integer;
  v_s2 integer;
  v_keep jsonb;
BEGIN
  -- Žaidėjų, turnyro ir lobby nekeičia.
  IF n.player1_id IS DISTINCT FROM p_old.player1_id
     OR n.player2_id IS DISTINCT FROM p_old.player2_id
     OR n.tournament_id IS DISTINCT FROM p_old.tournament_id
     OR (n.match_details ->> 'lobby_id') IS NOT NULL
  THEN
    RAISE EXCEPTION 'Draugiško mačo žaidėjų / turnyro keisti negalima'
      USING ERRCODE = '42501';
  END IF;

  v_result_changed :=
       n.winner_id IS DISTINCT FROM p_old.winner_id
    OR n.score_p1 IS DISTINCT FROM p_old.score_p1
    OR n.score_p2 IS DISTINCT FROM p_old.score_p2;

  -- Užbaigto / ginčijamo mačo statuso ir rezultato žaidėjai nebekeičia.
  IF COALESCE(p_old.status, '') IN ('completed', 'disputed') THEN
    IF n.status IS DISTINCT FROM p_old.status OR v_result_changed THEN
      RAISE EXCEPTION 'Mačas jau užbaigtas — rezultato keisti negalima'
        USING ERRCODE = '42501';
    END IF;
    n.completed_at := p_old.completed_at;
    n.submitter_id := p_old.submitter_id;
    n.submitted_at := p_old.submitted_at;
    n.dispute_reason := p_old.dispute_reason;
    n.dispute_created_at := p_old.dispute_created_at;
    n.dispute_by_user_id := p_old.dispute_by_user_id;
    RETURN n;
  END IF;

  -- Ginčo laukai — tik per submit_match_dispute RPC.
  n.dispute_reason := p_old.dispute_reason;
  n.dispute_created_at := p_old.dispute_created_at;
  n.dispute_by_user_id := p_old.dispute_by_user_id;

  IF n.status = 'played_waiting' THEN
    -- Rezultato pateikimas (ar kontrpasiūlymas). Laimėtojas — vienas iš
    -- žaidėjų ir atitinka rezultatą (jei jis skaitinis).
    IF n.winner_id IS NOT NULL
       AND n.winner_id IS DISTINCT FROM p_old.player1_id
       AND n.winner_id IS DISTINCT FROM p_old.player2_id THEN
      RAISE EXCEPTION 'Laimėtojas turi būti mačo žaidėjas' USING ERRCODE = '42501';
    END IF;
    v_s1 := public.qort_try_int(n.score_p1);
    v_s2 := public.qort_try_int(n.score_p2);
    IF n.winner_id IS NOT NULL AND v_s1 IS NOT NULL AND v_s2 IS NOT NULL
       AND ((v_s1 > v_s2 AND n.winner_id IS DISTINCT FROM p_old.player1_id)
         OR (v_s2 > v_s1 AND n.winner_id IS DISTINCT FROM p_old.player2_id)) THEN
      RAISE EXCEPTION 'Laimėtojas neatitinka rezultato' USING ERRCODE = '42501';
    END IF;

    IF p_old.status IS DISTINCT FROM 'played_waiting'
       OR v_result_changed
       OR p_old.submitter_id IS DISTINCT FROM v_uid
       OR p_old.submitted_at IS NULL
    THEN
      n.submitter_id := v_uid;
      n.submitted_at := now();
    ELSE
      n.submitter_id := p_old.submitter_id;
      n.submitted_at := p_old.submitted_at;
    END IF;
    n.completed_at := NULL;
    n.match_details := COALESCE(n.match_details, '{}'::jsonb)
      || jsonb_build_object(
           'entered_by', n.submitter_id,
           'score_entered_at', to_char(n.submitted_at AT TIME ZONE 'UTC',
                                       'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'));
    RETURN n;
  END IF;

  IF n.status = 'completed' THEN
    IF p_old.status IS DISTINCT FROM 'played_waiting' THEN
      RAISE EXCEPTION 'Pirma reikia pateikti rezultatą varžovo patvirtinimui'
        USING ERRCODE = '42501';
    END IF;
    IF v_result_changed THEN
      RAISE EXCEPTION 'Patvirtinamas rezultatas turi sutapti su pateiktu'
        USING ERRCODE = '42501';
    END IF;
    v_submitter := COALESCE(p_old.submitter_id,
                            CASE WHEN (p_old.match_details ->> 'entered_by') ~* '^[0-9a-f-]{36}$'
                                 THEN (p_old.match_details ->> 'entered_by')::uuid END);
    v_submitted := COALESCE(p_old.submitted_at,
                            (p_old.match_details ->> 'score_entered_at')::timestamptz,
                            p_old.updated_at);
    IF (v_submitter IS NULL OR v_submitter = v_uid)
       AND (v_submitted IS NULL
            OR now() < v_submitted + public.qort_friendly_confirm_timeout()) THEN
      RAISE EXCEPTION 'Rezultatą turi patvirtinti varžovas'
        USING ERRCODE = '42501';
    END IF;

    n.submitter_id := p_old.submitter_id;
    n.submitted_at := p_old.submitted_at;
    n.completed_at := now();
    -- Pateikto rezultato aprašo patvirtinantysis neperrašo.
    SELECT COALESCE(jsonb_object_agg(k, p_old.match_details -> k), '{}'::jsonb)
      INTO v_keep
      FROM unnest(ARRAY['entered_by', 'score_entered_at', 'score_str', 'is_no_score']) k
     WHERE p_old.match_details ? k;
    n.match_details := COALESCE(n.match_details, '{}'::jsonb) || v_keep;
    RETURN n;
  END IF;

  IF COALESCE(n.status, '') NOT IN
     ('pending', 'scheduled', 'active', 'ready', 'ongoing', 'in_progress', 'cancelled') THEN
    RAISE EXCEPTION 'Netinkamas draugiško mačo statusas: %', n.status
      USING ERRCODE = '42501';
  END IF;
  IF v_result_changed THEN
    RAISE EXCEPTION 'Rezultatą galima pateikti tik varžovo patvirtinimui'
      USING ERRCODE = '42501';
  END IF;
  n.submitter_id := p_old.submitter_id;
  n.submitted_at := p_old.submitted_at;
  n.completed_at := p_old.completed_at;
  RETURN n;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.qort_guard_friendly_match_update(public.matches, public.matches) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qort_guard_friendly_match_update(public.matches, public.matches) TO authenticated;

-- Ne SECURITY DEFINER: qort_is_client_call() turi matyti tikrąjį current_user.
-- SECURITY DEFINER RPC (auto_play_tournament_matches, auto_complete_... ir
-- pan.) ir service_role praeina nepakeisti.
CREATE OR REPLACE FUNCTION public.qort_guard_match_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_row public.matches;
  v_when timestamptz;
BEGIN
  IF NOT public.qort_is_client_call() THEN
    RETURN NEW;
  END IF;

  -- Draugiškas mačas: rezultatas tik su varžovo patvirtinimu (adminas — be ribų).
  IF public.qort_is_friendly_match(OLD.tournament_id, OLD.match_details)
     AND NOT public.qort_caller_is_admin()
  THEN
    RETURN public.qort_guard_friendly_match_update(OLD, NEW);
  END IF;

  IF public.qort_caller_controls_match(
       OLD.tournament_id, OLD.player1_id, OLD.player2_id, OLD.match_details)
  THEN
    RETURN NEW;
  END IF;

  -- Siauras kelias: pradedame nuo senos eilutės ir priimame tik leistinus
  -- pakeitimus. Visa kita tyliai atstatoma (kaip A dalies trigeriuose).
  v_row := OLD;
  v_row.updated_at := NEW.updated_at;

  IF NEW.player1_id IS DISTINCT FROM OLD.player1_id
     AND OLD.player1_id IS NULL
     AND public.qort_is_bracket_advancer(
           OLD.tournament_id, OLD.stage, OLD.round, NEW.player1_id)
  THEN
    v_row.player1_id := NEW.player1_id;
  END IF;

  IF NEW.player2_id IS DISTINCT FROM OLD.player2_id
     AND OLD.player2_id IS NULL
     AND public.qort_is_bracket_advancer(
           OLD.tournament_id, OLD.stage, OLD.round, NEW.player2_id)
  THEN
    v_row.player2_id := NEW.player2_id;
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status THEN
    v_when := COALESCE(OLD.scheduled_time, OLD.match_date);
    IF NEW.status = 'pending'
       AND v_row.player1_id IS NOT NULL
       AND v_row.player2_id IS NOT NULL THEN
      v_row.status := 'pending';
    ELSIF NEW.status = 'active'
          AND OLD.status = 'pending'
          AND v_when IS NOT NULL
          AND now() > v_when + interval '15 minutes' THEN
      v_row.status := 'active';
    END IF;
  END IF;

  RETURN v_row;
END;
$$;

-- -----------------------------------------------------------------------------
-- 4. Ginčas: ir draugiškiems mačams (pranešimas platformos adminams)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.submit_match_dispute(p_match_id uuid, p_reason text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  m public.matches%ROWTYPE;
  t_owner uuid;
  v_name text;
  v_body text;
  v_trimmed text;
  v_friendly boolean;
BEGIN
  v_trimmed := trim(p_reason);
  IF char_length(v_trimmed) < 10 THEN
    RAISE EXCEPTION 'Dispute reason must be at least 10 characters';
  END IF;

  SELECT * INTO m FROM public.matches WHERE id = p_match_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Match not found';
  END IF;

  IF NOT (m.player1_id = auth.uid() OR m.player2_id = auth.uid()) THEN
    RAISE EXCEPTION 'Only match participants can submit a dispute';
  END IF;

  v_friendly := public.qort_is_friendly_match(m.tournament_id, m.match_details);

  IF v_friendly THEN
    -- Ginčyti galima laukiantį patvirtinimo arba neseniai (7 d.) užbaigtą mačą.
    IF NOT (m.status = 'played_waiting'
            OR (m.status = 'completed'
                AND COALESCE(m.completed_at, m.updated_at) > now() - interval '7 days')) THEN
      RAISE EXCEPTION 'Šio mačo rezultato ginčyti nebegalima';
    END IF;
  ELSE
    SELECT owner_id INTO t_owner
    FROM public.tournaments
    WHERE id = m.tournament_id;

    IF t_owner IS NULL THEN
      RAISE EXCEPTION 'Tournament owner not found';
    END IF;
  END IF;

  UPDATE public.matches
  SET
    status = 'disputed',
    dispute_reason = v_trimmed,
    dispute_created_at = now(),
    dispute_by_user_id = auth.uid()
  WHERE id = p_match_id;

  SELECT COALESCE(NULLIF(trim(nickname), ''), NULLIF(trim(name), ''), 'Žaidėjas')
  INTO v_name
  FROM public.profiles
  WHERE id = auth.uid();

  v_body := v_name || ': ' || left(v_trimmed, 60);
  IF char_length(v_trimmed) > 60 THEN
    v_body := v_body || '...';
  END IF;

  IF v_friendly THEN
    INSERT INTO public.user_notifications (user_id, type, title, body, payload)
    SELECT p.id, 'match_dispute', 'Naujas draugiško mačo ginčas', v_body,
           jsonb_build_object('match_id', m.id, 'friendly', true)
    FROM public.profiles p
    WHERE p.is_super_admin = true
       OR p.is_admin = true
       OR lower(COALESCE(p.role, '')) IN ('admin', 'superadmin');
  ELSE
    INSERT INTO public.user_notifications (user_id, type, title, body, payload)
    VALUES (
      t_owner,
      'match_dispute',
      'Naujas ginčas turnyre',
      v_body,
      jsonb_build_object(
        'tournament_id', m.tournament_id,
        'match_id', m.id
      )
    );
  END IF;
END;
$$;

-- -----------------------------------------------------------------------------
-- 5. Auto-patvirtinimas: draugiškiems 24 val., kitiems 1 val.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.auto_complete_stale_matches()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r RECORD;
  v_entered_at timestamptz;
  v_timeout interval;
  v_s1 integer;
  v_s2 integer;
  v_winner_id uuid;
BEGIN
  FOR r IN
    SELECT id, tournament_id, score_p1, score_p2, player1_id, player2_id,
           match_details, submitted_at, updated_at
    FROM public.matches
    WHERE status = 'played_waiting'
  LOOP
    IF public.qort_is_friendly_match(r.tournament_id, r.match_details) THEN
      v_timeout := public.qort_friendly_confirm_timeout();
      v_entered_at := COALESCE(
        r.submitted_at,
        (r.match_details->>'score_entered_at')::timestamptz,
        r.updated_at
      );
    ELSE
      v_timeout := interval '1 hour';
      v_entered_at := COALESCE(
        (r.match_details->>'score_entered_at')::timestamptz,
        r.submitted_at,
        r.updated_at
      );
    END IF;

    IF v_entered_at IS NULL OR v_entered_at >= now() - v_timeout THEN
      CONTINUE;
    END IF;

    v_s1 := public.qort_try_int(r.score_p1);
    v_s2 := public.qort_try_int(r.score_p2);
    v_winner_id := CASE
      WHEN v_s1 > v_s2 THEN r.player1_id
      WHEN v_s2 > v_s1 THEN r.player2_id
      ELSE NULL
    END;

    UPDATE public.matches
    SET status = 'completed',
        winner_id = COALESCE(winner_id, v_winner_id),
        completed_at = COALESCE(completed_at, now())
    WHERE id = r.id;
  END LOOP;
END;
$$;

REVOKE ALL ON FUNCTION public.auto_complete_stale_matches() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.auto_complete_stale_matches() TO service_role;
