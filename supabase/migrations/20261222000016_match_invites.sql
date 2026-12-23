-- =============================================================================
-- QORT: Mačo laiko kvietimai
--   * vienas kvietimas (laikas + aikštelė) keliems varžovams iš karto;
--   * laiką gauna pirmas priėmęs, kitiems kvietimas atšaukiamas;
--   * komandoje balsuoja nariai, kapitonas gali nuspręsti iš karto;
--   * XP už išsiųstą ir priimtą kvietimą — po kartą už mačą;
--   * priminimas likus 3 ir 1 dienai iki termino.
-- Terminas — etapo pabaigos data (jei nenurodyta — turnyro).
-- =============================================================================
BEGIN;

-- -----------------------------------------------------------------------------
-- 1. Kuri komanda užregistruota
-- -----------------------------------------------------------------------------
ALTER TABLE public.tournament_participants
  ADD COLUMN IF NOT EXISTS team_id uuid REFERENCES public.teams (id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_tp_team_id
  ON public.tournament_participants (team_id) WHERE team_id IS NOT NULL;

-- Komandą įrašo tik registracija: kitaip svetimos komandos nariai gautų kvietimus.
CREATE OR REPLACE FUNCTION public.qort_guard_participant_team()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF public.qort_is_client_call() THEN
    NEW.team_id := CASE WHEN TG_OP = 'UPDATE' THEN OLD.team_id END;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS qort_guard_participant_team ON public.tournament_participants;
CREATE TRIGGER qort_guard_participant_team
  BEFORE INSERT OR UPDATE ON public.tournament_participants
  FOR EACH ROW EXECUTE FUNCTION public.qort_guard_participant_team();

-- Parametras pridedamas senąją versiją pakeičiant, kad neliktų dviejų.
DROP FUNCTION IF EXISTS public.register_for_tournament(uuid, text, text);
CREATE OR REPLACE FUNCTION public.register_for_tournament(p_tournament_id uuid, p_team_name text DEFAULT NULL::text, p_division text DEFAULT NULL::text, p_team_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_user_id uuid;
  v_tournament RECORD;
  v_current_count integer;
  v_user_rp integer;
  v_user_xp integer;
  v_payment_status text;
  v_participant_id uuid;
  v_xp_awarded integer := 0;
BEGIN
  v_user_id := auth.uid();
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_authenticated');
  END IF;

  SELECT * INTO v_tournament
  FROM public.tournaments
  WHERE id = p_tournament_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'tournament_not_found');
  END IF;

  -- 'draft' = renginys dar nepatvirtintas (patvirtinus tampa 'open')
  IF v_tournament.status NOT IN ('registration', 'ready', 'open') THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'registration_closed',
      'status', v_tournament.status
    );
  END IF;

  IF v_tournament.start_date IS NOT NULL
     AND v_tournament.start_date < NOW() THEN
    RETURN jsonb_build_object('success', false, 'error', 'deadline_passed');
  END IF;

  SELECT COUNT(*) INTO v_current_count
  FROM public.tournament_participants
  WHERE tournament_id = p_tournament_id;

  IF COALESCE(v_tournament.is_unlimited_participants, FALSE) = FALSE
     AND v_tournament.max_participants IS NOT NULL
     AND v_current_count >= v_tournament.max_participants THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'tournament_full',
      'current', v_current_count,
      'max', v_tournament.max_participants
    );
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.tournament_participants
    WHERE tournament_id = p_tournament_id AND user_id = v_user_id
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'already_registered');
  END IF;

  IF p_team_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.team_members
                   WHERE team_id = p_team_id AND user_id = v_user_id) THEN
      RETURN jsonb_build_object('success', false, 'error', 'not_team_member');
    END IF;
    IF EXISTS (SELECT 1 FROM public.tournament_participants
               WHERE tournament_id = p_tournament_id AND team_id = p_team_id) THEN
      RETURN jsonb_build_object('success', false, 'error', 'team_already_registered');
    END IF;
  END IF;

  IF v_tournament.min_rp IS NOT NULL OR v_tournament.max_rp IS NOT NULL THEN
    SELECT official_rp INTO v_user_rp
    FROM public.user_sports
    WHERE user_id = v_user_id AND sport = v_tournament.sport;

    IF v_user_rp IS NULL THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'sport_not_registered',
        'sport', v_tournament.sport
      );
    END IF;

    IF v_tournament.min_rp IS NOT NULL AND v_user_rp < v_tournament.min_rp THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'rp_too_low',
        'user_rp', v_user_rp,
        'required_min', v_tournament.min_rp
      );
    END IF;

    IF v_tournament.max_rp IS NOT NULL AND v_user_rp > v_tournament.max_rp THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'rp_too_high',
        'user_rp', v_user_rp,
        'required_max', v_tournament.max_rp
      );
    END IF;
  END IF;

  IF v_tournament.min_xp IS NOT NULL AND v_tournament.min_xp > 0 THEN
    SELECT xp INTO v_user_xp FROM public.profiles WHERE id = v_user_id;
    IF COALESCE(v_user_xp, 0) < v_tournament.min_xp THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'xp_too_low',
        'user_xp', COALESCE(v_user_xp, 0),
        'required_min', v_tournament.min_xp
      );
    END IF;
  END IF;

  IF v_tournament.entry_fee IS NOT NULL AND v_tournament.entry_fee > 0 THEN
    v_payment_status := 'unpaid';
  ELSE
    v_payment_status := 'not_required';
  END IF;

  INSERT INTO public.tournament_participants (
    tournament_id, user_id, team_name, division,
    payment_status, status, created_at, team_id
  ) VALUES (
    p_tournament_id, v_user_id, p_team_name, p_division,
    v_payment_status, 'confirmed', NOW(), p_team_id
  )
  RETURNING id INTO v_participant_id;

  -- XP: tik ne už savo turnyrą, 1 kartą turnyrui (net jei išsiregistravo
  -- ir vėl užsiregistravo), ne daugiau 5 per dieną.
  IF v_tournament.owner_id IS DISTINCT FROM v_user_id
     AND NOT public.qort_ledger_has(v_user_id, 'tournament_registered', p_tournament_id)
     AND public.qort_ledger_count_today(v_user_id, 'tournament_registered') < 5 THEN
    PERFORM public.award_points(
      v_user_id, 'xp', 25,
      'tournament_registered',
      'Užregistruotas: ' || COALESCE(v_tournament.name, 'Turnyras'),
      p_tournament_id, 'tournament_participant',
      jsonb_build_object('tournament_id', p_tournament_id)
    );
    v_xp_awarded := 25;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'participant_id', v_participant_id,
    'payment_status', v_payment_status,
    'entry_fee', v_tournament.entry_fee,
    'needs_payment', v_payment_status = 'unpaid',
    'tournament_name', v_tournament.name,
    'xp_awarded', v_xp_awarded
  );
END;
$function$;
REVOKE EXECUTE ON FUNCTION public.register_for_tournament(uuid, text, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_for_tournament(uuid, text, text, uuid) TO authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 2. Balsai, XP taisyklės
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.match_invite_votes (
  match_id uuid NOT NULL REFERENCES public.matches (id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
  accepts boolean NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (match_id, user_id)
);
-- Pasiekiama tik per žemiau esančias funkcijas.
ALTER TABLE public.match_invite_votes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.match_invite_votes FROM PUBLIC, anon, authenticated;

CREATE INDEX IF NOT EXISTS idx_matches_active_proposal
  ON public.matches (proposed_date) WHERE is_proposal_active;

INSERT INTO public.xp_rules (action_code, xp_amount, description) VALUES
  ('match_invite_sent', 10, 'Pasiūlytas mačo laikas'),
  ('match_invite_accepted', 20, 'Priimtas mačo laikas')
ON CONFLICT (action_code) DO NOTHING;

-- -----------------------------------------------------------------------------
-- 3. Vidinės funkcijos
-- -----------------------------------------------------------------------------
-- Paskutinė diena, kai mačą dar galima sužaisti.
CREATE OR REPLACE FUNCTION public.qort_match_deadline(p_tournament_id uuid, p_stage text)
RETURNS date
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_raw text := public.qort_match_stage(p_tournament_id, p_stage) ->> 'end_date';
BEGIN
  IF v_raw ~ '^\d{4}-\d{2}-\d{2}$' THEN
    RETURN v_raw::date;
  ELSIF v_raw ~ '^\d{4}-\d{2}-\d{2}[T ]' THEN
    RETURN (v_raw::timestamptz AT TIME ZONE 'Europe/Vilnius')::date;
  END IF;
  RETURN (SELECT (t.end_date AT TIME ZONE 'Europe/Vilnius')::date
          FROM public.tournaments t WHERE t.id = p_tournament_id);
END;
$$;

-- Kas dalyvauja mačo derinime. can_decide — užregistravęs žaidėjas ir komandos
-- kapitonas. Balsuoja tik kapitono pakviesti nariai.
CREATE OR REPLACE FUNCTION public.qort_match_people(m public.matches)
RETURNS TABLE (side integer, user_id uuid, can_decide boolean, team_id uuid)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
  WITH sides AS (
    SELECT s.side, s.player_id, tm.id AS team_id, tm.creator_id
    FROM (VALUES (1, m.player1_id), (2, m.player2_id)) AS s(side, player_id)
    LEFT JOIN public.tournament_participants tp
      ON tp.tournament_id = m.tournament_id AND tp.user_id = s.player_id
    LEFT JOIN public.teams tm ON tm.id = tp.team_id
    WHERE s.player_id IS NOT NULL
  ), people AS (
    SELECT s.side, s.player_id AS user_id, true AS can_decide, s.team_id FROM sides s
    UNION ALL
    SELECT s.side, s.creator_id, true, s.team_id FROM sides s WHERE s.creator_id IS NOT NULL
    UNION ALL
    SELECT s.side, mem.user_id, false, s.team_id
    FROM sides s
    JOIN public.team_members mem ON mem.team_id = s.team_id
    WHERE EXISTS (SELECT 1 FROM public.team_invitations i
                  WHERE i.team_id = s.team_id AND i.invited_user_id = mem.user_id
                    AND i.invited_by = s.creator_id AND i.status = 'accepted')
  )
  SELECT p.side, p.user_id, bool_or(p.can_decide), p.team_id
  FROM people p
  -- Žaidžiantis abiejose komandose už varžovą nebalsuoja.
  WHERE p.can_decide OR NOT EXISTS (
    SELECT 1 FROM people o WHERE o.user_id = p.user_id AND o.side <> p.side)
  GROUP BY p.side, p.user_id, p.team_id;
$$;

-- Kiek komandos žaidėjų turi tikti laikas.
CREATE OR REPLACE FUNCTION public.qort_match_needed(m public.matches, p_side integer)
RETURNS integer
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT GREATEST(1, LEAST(count(*)::integer, COALESCE(
    (SELECT substring(t.format_code FROM '^(\d{1,2})[vxVX]')::integer
     FROM public.tournaments t WHERE t.id = m.tournament_id),
    (SELECT tm.players_on_court FROM public.teams tm WHERE tm.id = max(p.team_id::text)::uuid),
    1)))
  FROM public.qort_match_people(m) p WHERE p.side = p_side;
$$;

CREATE OR REPLACE FUNCTION public.qort_match_side_name(p_tournament_id uuid, p_user_id uuid)
RETURNS text
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    (SELECT NULLIF(btrim(tp.team_name), '') FROM public.tournament_participants tp
     WHERE tp.tournament_id = p_tournament_id AND tp.user_id = p_user_id LIMIT 1),
    (SELECT COALESCE(NULLIF(btrim(p.nickname), ''), NULLIF(btrim(p.name), ''))
     FROM public.profiles p WHERE p.id = p_user_id),
    'Varžovas');
$$;

-- Ar žaidėjas maždaug tuo metu jau turi suderintą mačą.
CREATE OR REPLACE FUNCTION public.qort_player_busy(p_user_id uuid, p_when timestamptz, p_except uuid)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.matches m
    WHERE p_user_id IN (m.player1_id, m.player2_id)
      AND m.id IS DISTINCT FROM p_except
      AND m.status IN ('pending', 'scheduled', 'active')
      AND COALESCE(m.scheduled_time, m.match_date) > p_when - interval '1 hour'
      AND COALESCE(m.scheduled_time, m.match_date) < p_when + interval '1 hour');
$$;

CREATE OR REPLACE FUNCTION public.qort_notify_match(
  p_users uuid[], p_type text, p_title text, p_body text, m public.matches)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  INSERT INTO public.user_notifications (user_id, type, title, body, payload)
  SELECT u.id, p_type, p_title,
         COALESCE((SELECT 'Turnyras „' || t.name || '“. ' FROM public.tournaments t
                   WHERE t.id = m.tournament_id), '') || p_body,
         jsonb_strip_nulls(jsonb_build_object('tournament_id', m.tournament_id, 'match_id', m.id))
  FROM (SELECT DISTINCT unnest(p_users) AS id) x JOIN auth.users u USING (id);
$$;

-- Kvietimas nebegalioja: jo pranešimai paslepiami, balsai ištrinami.
CREATE OR REPLACE FUNCTION public.qort_close_match_invite(p_match_id uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  UPDATE public.user_notifications SET read_at = now()
  WHERE type = 'match_invite' AND read_at IS NULL AND payload ->> 'match_id' = p_match_id::text;
  DELETE FROM public.match_invite_votes WHERE match_id = p_match_id;
$$;

-- XP už kvietimą: tik turnyre ir tik vieną kartą už mačą.
CREATE OR REPLACE FUNCTION public.qort_grant_invite_xp(p_user_id uuid, p_action text, m public.matches)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF m.tournament_id IS NULL OR public.qort_ledger_has(p_user_id, p_action, m.id) THEN
    RETURN 0;
  END IF;
  RETURN public.qort_grant_xp(p_user_id, p_action, m.id, 'match',
                              jsonb_build_object('tournament_id', m.tournament_id));
END;
$$;

-- -----------------------------------------------------------------------------
-- 4. Kvietimo siuntimas
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.send_match_invites(
  p_match_ids uuid[], p_when timestamptz, p_location text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_location text := left(btrim(COALESCE(p_location, '')), 120);
  v_label text := to_char(p_when AT TIME ZONE 'Europe/Vilnius', 'MM-DD HH24:MI');
  m public.matches;
  v_side integer;
  v_me uuid;
  v_deadline date;
  v_reason text;
  v_sent integer := 0;
  v_xp integer := 0;
  v_skipped jsonb := '[]'::jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Reikia prisijungti' USING ERRCODE = '42501';
  END IF;
  IF p_when IS NULL OR p_when <= now() THEN
    RAISE EXCEPTION 'Pasirinkite laiką ateityje';
  END IF;
  IF v_location = '' THEN
    RAISE EXCEPTION 'Nurodykite aikštelę';
  END IF;
  IF COALESCE(cardinality(p_match_ids), 0) NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Pasirinkite nuo 1 iki 100 varžovų';
  END IF;

  -- Tų pačių žaidėjų kvietimai tvarkomi paeiliui, kad laikas neatitektų dviem.
  PERFORM pg_advisory_xact_lock(hashtextextended('invite:' || x.id, 0))
  FROM (SELECT DISTINCT p.id FROM public.matches q,
               LATERAL (VALUES (q.player1_id), (q.player2_id)) AS p(id)
        WHERE q.id = ANY (p_match_ids) AND p.id IS NOT NULL ORDER BY 1) x;

  FOR m IN SELECT * FROM public.matches WHERE id = ANY (p_match_ids) ORDER BY id FOR UPDATE
  LOOP
    SELECT p.side INTO v_side FROM public.qort_match_people(m) p
    WHERE p.user_id = v_uid AND p.can_decide ORDER BY p.side LIMIT 1;
    v_me := CASE v_side WHEN 1 THEN m.player1_id WHEN 2 THEN m.player2_id END;
    v_deadline := public.qort_match_deadline(m.tournament_id, m.stage);
    v_reason := CASE
      WHEN v_side IS NULL OR (m.match_details ->> 'lobby_id') IS NOT NULL THEN 'not_player'
      WHEN m.player1_id IS NULL OR m.player2_id IS NULL THEN 'no_opponent'
      WHEN COALESCE(m.status, 'pending') NOT IN ('pending', 'scheduled', 'active')
        OR public.qort_tournament_is_closed(m.tournament_id) THEN 'closed'
      WHEN m.stage = 'ladder' AND COALESCE(m.status, 'pending') = 'pending' THEN 'challenge'
      WHEN COALESCE(m.scheduled_time, m.match_date) IS NOT NULL THEN 'has_time'
      WHEN COALESCE(public.qort_match_stage(m.tournament_id, m.stage)
                    ->> 'scheduling_type', '') LIKE 'Organizatorius%' THEN 'organizer'
      -- Praėjus terminui dar galima susitarti: turnyras dėl to nesustoja.
      WHEN v_deadline >= (now() AT TIME ZONE 'Europe/Vilnius')::date
        AND (p_when AT TIME ZONE 'Europe/Vilnius')::date > v_deadline THEN 'deadline'
      WHEN public.qort_player_busy(v_me, p_when, m.id) THEN 'busy'
    END;
    IF v_reason IS NOT NULL THEN
      v_skipped := v_skipped || jsonb_build_object('match_id', m.id, 'reason', v_reason);
      CONTINUE;
    END IF;

    PERFORM public.qort_close_match_invite(m.id);
    UPDATE public.matches
    SET proposed_date = p_when, proposed_location = v_location,
        proposer_id = v_me, is_proposal_active = true
    WHERE id = m.id;
    INSERT INTO public.match_chat (match_id, user_id, content)
    VALUES (m.id, v_uid, '📅 Pasiūlė laiką: ' || v_label || ' @ ' || v_location);
    PERFORM public.qort_notify_match(
      ARRAY(SELECT p.user_id FROM public.qort_match_people(m) p WHERE p.side <> v_side),
      'match_invite', 'Kvietimas žaisti',
      public.qort_match_side_name(m.tournament_id, v_me) || ' kviečia žaisti ' || v_label
        || ', ' || v_location || '. Priimkite arba atmeskite.', m);
    v_xp := v_xp + public.qort_grant_invite_xp(v_uid, 'match_invite_sent', m);
    v_sent := v_sent + 1;
  END LOOP;

  RETURN jsonb_build_object('sent', v_sent, 'xp', v_xp, 'skipped', v_skipped);
END;
$$;

-- -----------------------------------------------------------------------------
-- 5. Atsakymas į kvietimą
-- -----------------------------------------------------------------------------
-- p_when — laikas, kurį žmogus matė: pakeisto kvietimo netyčia nepriims.
CREATE OR REPLACE FUNCTION public.answer_match_invite(
  p_match_id uuid, p_accept boolean, p_when timestamptz)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  m public.matches;
  o public.matches;
  v_side integer;
  v_decides boolean;
  v_me uuid;
  v_label text;
  v_yes integer;
  v_no integer;
  v_needed integer;
  v_roster integer;
  v_result boolean;
  v_voters uuid[];
  v_xp integer := 0;
  v_got integer;
  r uuid;
BEGIN
  IF v_uid IS NULL OR p_accept IS NULL THEN
    RAISE EXCEPTION 'Reikia prisijungti' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO m FROM public.matches WHERE id = p_match_id;
  PERFORM pg_advisory_xact_lock(hashtextextended('invite:' || x.id, 0))
  FROM (SELECT DISTINCT p.id FROM (VALUES (m.player1_id), (m.player2_id)) AS p(id)
        WHERE p.id IS NOT NULL ORDER BY 1) x;
  SELECT * INTO m FROM public.matches WHERE id = p_match_id FOR UPDATE;

  SELECT p.side, p.can_decide INTO v_side, v_decides FROM public.qort_match_people(m) p
  WHERE p.user_id = v_uid AND p.side <> CASE m.proposer_id WHEN m.player1_id THEN 1
                                                           WHEN m.player2_id THEN 2 ELSE 0 END
  ORDER BY p.can_decide DESC LIMIT 1;
  IF v_side IS NULL OR (m.match_details ->> 'lobby_id') IS NOT NULL
     OR (v_uid IN (m.player1_id, m.player2_id) AND v_uid = m.proposer_id) THEN
    RAISE EXCEPTION 'Šis kvietimas skirtas ne jums' USING ERRCODE = '42501';
  END IF;
  IF NOT COALESCE(m.is_proposal_active, false)
     OR m.proposer_id IS NULL OR m.proposed_date IS NULL
     OR m.proposed_date IS DISTINCT FROM p_when
     OR m.scheduled_time IS NOT NULL
     OR COALESCE(m.status, 'pending') NOT IN ('pending', 'scheduled', 'active')
     OR public.qort_tournament_is_closed(m.tournament_id) THEN
    RAISE EXCEPTION 'Kvietimas nebegalioja';
  END IF;
  IF p_accept AND m.proposed_date <= now() THEN
    RAISE EXCEPTION 'Pasiūlytas laikas jau praėjo';
  END IF;
  v_me := CASE v_side WHEN 1 THEN m.player1_id ELSE m.player2_id END;
  v_label := to_char(m.proposed_date AT TIME ZONE 'Europe/Vilnius', 'MM-DD HH24:MI')
             || COALESCE(', ' || NULLIF(btrim(m.proposed_location), ''), '');

  INSERT INTO public.match_invite_votes AS v (match_id, user_id, accepts)
  VALUES (m.id, v_uid, p_accept)
  ON CONFLICT (match_id, user_id) DO UPDATE SET accepts = EXCLUDED.accepts, created_at = now();
  UPDATE public.user_notifications SET read_at = now()
  WHERE user_id = v_uid AND type = 'match_invite' AND read_at IS NULL
    AND payload ->> 'match_id' = m.id::text;

  SELECT count(*) FILTER (WHERE v.accepts), count(*) FILTER (WHERE NOT v.accepts), count(*),
         array_agg(p.user_id) FILTER (WHERE v.accepts)
  INTO v_yes, v_no, v_roster, v_voters
  FROM public.qort_match_people(m) p
  LEFT JOIN public.match_invite_votes v ON v.match_id = m.id AND v.user_id = p.user_id
  WHERE p.side = v_side;
  v_needed := public.qort_match_needed(m, v_side);
  v_result := CASE WHEN v_decides THEN p_accept
                   WHEN v_yes >= v_needed THEN true
                   WHEN v_roster - v_no < v_needed THEN false END;

  IF v_result IS NULL THEN
    RETURN jsonb_build_object('state', 'waiting', 'yes', v_yes, 'no', v_no,
                              'needed', v_needed, 'xp', 0);
  END IF;

  IF NOT v_result THEN
    UPDATE public.matches SET is_proposal_active = false, proposed_date = NULL WHERE id = m.id;
    PERFORM public.qort_close_match_invite(m.id);
    INSERT INTO public.match_chat (match_id, user_id, content)
    VALUES (m.id, v_uid, '❌ Netinka pasiūlytas laikas. Derinkime kitą.');
    PERFORM public.qort_notify_match(
      ARRAY(SELECT p.user_id FROM public.qort_match_people(m) p
            WHERE p.side <> v_side AND p.can_decide),
      'match_invite_answer', 'Laikas netinka',
      public.qort_match_side_name(m.tournament_id, v_me) || ' negali ' || v_label
        || '. Pasiūlykite kitą laiką.', m);
    RETURN jsonb_build_object('state', 'rejected', 'yes', v_yes, 'no', v_no,
                              'needed', v_needed, 'xp', 0);
  END IF;

  IF public.qort_player_busy(m.proposer_id, m.proposed_date, m.id) THEN
    RAISE EXCEPTION 'Varžovas tuo metu jau turi kitą mačą';
  END IF;
  IF public.qort_player_busy(v_me, m.proposed_date, m.id) THEN
    RAISE EXCEPTION 'Tuo metu jau turite kitą suderintą mačą';
  END IF;

  -- scheduled_time rodo tvarkaraštis, organizatoriaus pultas ir priminimai.
  UPDATE public.matches
  SET scheduled_time = m.proposed_date, match_date = m.proposed_date,
      location = m.proposed_location, status = 'active',
      is_proposal_active = false, proposed_date = NULL
  WHERE id = m.id;
  PERFORM public.qort_close_match_invite(m.id);
  INSERT INTO public.match_chat (match_id, user_id, content)
  VALUES (m.id, v_uid, '✅ Sutiko su laiku: ' || v_label);

  PERFORM public.qort_notify_match(
    ARRAY(SELECT p.user_id FROM public.qort_match_people(m) p WHERE p.side <> v_side),
    'match_invite_answer', 'Mačas suderintas',
    public.qort_match_side_name(m.tournament_id, v_me) || ' priėmė kvietimą: ' || v_label || '.', m);
  PERFORM public.qort_notify_match(
    ARRAY(SELECT p.user_id FROM public.qort_match_people(m) p
          WHERE p.side = v_side AND p.user_id <> v_uid),
    'match_invite_answer', 'Mačas suderintas',
    'Žaidžiate su ' || public.qort_match_side_name(m.tournament_id, m.proposer_id)
      || ': ' || v_label || '.', m);

  FOREACH r IN ARRAY COALESCE(v_voters, ARRAY[v_uid]) LOOP
    v_got := public.qort_grant_invite_xp(r, 'match_invite_accepted', m);
    IF r = v_uid THEN v_xp := v_got; END IF;
  END LOOP;

  -- Tas pats laikas kitiems nebesiūlomas.
  FOR o IN
    SELECT * FROM public.matches q
    WHERE q.is_proposal_active AND q.id <> m.id
      AND q.proposer_id IN (m.player1_id, m.player2_id)
      AND q.proposed_date > m.proposed_date - interval '1 hour'
      AND q.proposed_date < m.proposed_date + interval '1 hour'
    ORDER BY q.id FOR UPDATE
  LOOP
    UPDATE public.matches SET is_proposal_active = false, proposed_date = NULL WHERE id = o.id;
    PERFORM public.qort_close_match_invite(o.id);
    PERFORM public.qort_notify_match(
      ARRAY(SELECT p.user_id FROM public.qort_match_people(o) p
            WHERE p.side <> CASE o.proposer_id WHEN o.player1_id THEN 1 ELSE 2 END),
      'match_invite_answer', 'Laikas jau užimtas',
      public.qort_match_side_name(o.tournament_id, o.proposer_id) || ' '
        || to_char(o.proposed_date AT TIME ZONE 'Europe/Vilnius', 'MM-DD HH24:MI')
        || ' jau žaidžia kitą mačą. Pasiūlykite kitą laiką.', o);
  END LOOP;

  RETURN jsonb_build_object('state', 'accepted', 'yes', v_yes, 'no', v_no,
                            'needed', v_needed, 'xp', v_xp);
END;
$$;

-- -----------------------------------------------------------------------------
-- 6. Man skirti kvietimai (ir kaip komandos nariui)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.my_match_invites()
RETURNS jsonb
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'match_id', m.id,
    'tournament_id', m.tournament_id,
    'tournament_name', (SELECT t.name FROM public.tournaments t WHERE t.id = m.tournament_id),
    'opponent_name', public.qort_match_side_name(m.tournament_id, m.proposer_id),
    'proposed_date', m.proposed_date,
    'proposed_location', m.proposed_location,
    'can_decide', me.can_decide,
    'can_counter', auth.uid() IN (m.player1_id, m.player2_id),
    'roster', s.roster,
    'yes', s.yes,
    'no', s.no,
    'needed', public.qort_match_needed(m, me.side),
    'my_vote', s.mine) ORDER BY m.proposed_date), '[]'::jsonb)
  FROM public.matches m
  CROSS JOIN LATERAL (
    SELECT p.side, p.can_decide FROM public.qort_match_people(m) p
    WHERE p.user_id = auth.uid()
      AND p.side <> CASE m.proposer_id WHEN m.player1_id THEN 1 WHEN m.player2_id THEN 2 ELSE 0 END
    ORDER BY p.can_decide DESC LIMIT 1) me
  CROSS JOIN LATERAL (
    SELECT count(*) AS roster, count(*) FILTER (WHERE v.accepts) AS yes,
           count(*) FILTER (WHERE NOT v.accepts) AS no,
           bool_or(v.accepts) FILTER (WHERE p.user_id = auth.uid()) AS mine
    FROM public.qort_match_people(m) p
    LEFT JOIN public.match_invite_votes v ON v.match_id = m.id AND v.user_id = p.user_id
    WHERE p.side = me.side) s
  WHERE m.is_proposal_active
    AND m.proposed_date > now()
    AND m.proposer_id IN (m.player1_id, m.player2_id)
    AND m.proposer_id <> auth.uid()
    AND m.scheduled_time IS NULL
    AND COALESCE(m.status, 'pending') IN ('pending', 'scheduled', 'active')
    AND (m.match_details ->> 'lobby_id') IS NULL
    AND NOT public.qort_tournament_is_closed(m.tournament_id);
$$;

-- Žaidėjas negali įrašyti kvietimo varžovo vardu ir pats jo priimti.
CREATE OR REPLACE FUNCTION public.qort_guard_match_proposal()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF public.qort_is_client_call() AND NEW.is_proposal_active
     AND NEW.proposer_id IS DISTINCT FROM auth.uid()
     AND NOT public.qort_caller_is_admin() THEN
    RAISE EXCEPTION 'Laiką galima siūlyti tik savo vardu' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS qort_guard_match_proposal ON public.matches;
CREATE TRIGGER qort_guard_match_proposal
  BEFORE UPDATE ON public.matches
  FOR EACH ROW
  WHEN (NEW.is_proposal_active AND (
        NOT COALESCE(OLD.is_proposal_active, false)
        OR NEW.proposer_id IS DISTINCT FROM OLD.proposer_id
        OR NEW.proposed_date IS DISTINCT FROM OLD.proposed_date
        OR NEW.proposed_location IS DISTINCT FROM OLD.proposed_location))
  EXECUTE FUNCTION public.qort_guard_match_proposal();

-- -----------------------------------------------------------------------------
-- 7. Priminimas prieš terminą: vienas žaidėjui už etapą, ne už kiekvieną mačą
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_send_deadline_reminders()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_today date := (now() AT TIME ZONE 'Europe/Vilnius')::date;
  v_count integer;
BEGIN
  WITH open AS (
    SELECT m.*, public.qort_match_deadline(m.tournament_id, m.stage) AS deadline
    FROM public.matches m
    JOIN public.tournaments t ON t.id = m.tournament_id
    WHERE t.finished_at IS NULL
      AND COALESCE(t.status, '') NOT IN ('finished', 'cancelled', 'archived')
      AND m.player1_id IS NOT NULL AND m.player2_id IS NOT NULL
      AND COALESCE(m.status, 'pending') IN ('pending', 'scheduled', 'active')
      AND (m.scheduled_time IS NULL OR m.scheduled_time < now())
      AND COALESCE(public.qort_match_stage(m.tournament_id, m.stage)
                   ->> 'scheduling_type', '') NOT LIKE 'Organizatorius%'
  ), due AS (
    SELECT u.id AS user_id, o.tournament_id, o.stage, o.deadline, count(*) AS n
    FROM open o
    CROSS JOIN LATERAL (VALUES (o.player1_id), (o.player2_id)) AS u(id)
    WHERE o.deadline - v_today IN (1, 3)
    GROUP BY 1, 2, 3, 4
  )
  INSERT INTO public.user_notifications (user_id, type, title, body, payload)
  SELECT d.user_id, 'match_deadline',
         CASE d.deadline - v_today WHEN 1 THEN 'Rytoj paskutinė diena' ELSE 'Liko 3 dienos' END,
         'Turnyras „' || t.name || '“. Nesužaistų mačų: ' || d.n
           || '. Sužaiskite iki ' || to_char(d.deadline, 'MM-DD') || ' imtinai.',
         jsonb_build_object('tournament_id', d.tournament_id, 'key', k.key)
  FROM due d
  JOIN public.tournaments t ON t.id = d.tournament_id
  JOIN auth.users au ON au.id = d.user_id
  CROSS JOIN LATERAL (SELECT concat_ws(':', d.stage, d.deadline, d.deadline - v_today) AS key) k
  WHERE NOT EXISTS (
    SELECT 1 FROM public.user_notifications n
    WHERE n.user_id = d.user_id AND n.type = 'match_deadline'
      AND n.payload ->> 'tournament_id' = d.tournament_id::text
      AND n.payload ->> 'key' = k.key);
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

SELECT cron.schedule('qort_deadline_reminders', '0 8 * * *',
                     'SELECT public.qort_send_deadline_reminders();');

-- -----------------------------------------------------------------------------
-- 8. Teisės
-- -----------------------------------------------------------------------------
REVOKE EXECUTE ON FUNCTION
  public.qort_match_people(public.matches),
  public.qort_match_needed(public.matches, integer),
  public.qort_match_side_name(uuid, uuid),
  public.qort_match_deadline(uuid, text),
  public.qort_player_busy(uuid, timestamptz, uuid),
  public.qort_notify_match(uuid[], text, text, text, public.matches),
  public.qort_close_match_invite(uuid),
  public.qort_grant_invite_xp(uuid, text, public.matches),
  public.qort_send_deadline_reminders()
FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION
  public.send_match_invites(uuid[], timestamptz, text),
  public.answer_match_invite(uuid, boolean, timestamptz),
  public.my_match_invites()
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.send_match_invites(uuid[], timestamptz, text),
  public.answer_match_invite(uuid, boolean, timestamptz),
  public.my_match_invites()
TO authenticated;

COMMIT;
