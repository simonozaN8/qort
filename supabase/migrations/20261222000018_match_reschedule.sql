-- =============================================================================
-- QORT: Sutarto mačo perkėlimas, atšaukimas ir priminimai
--   * perkelti — varžovui sutikus; kol nesutiko, galioja senas laikas;
--   * atšaukti galima nurodžius priežastį, bet mačą vis tiek reikia sužaisti
--     iki termino; tą patį turnyro mačą viena pusė atšaukia iki 2 kartų;
--   * organizatoriaus skirto laiko žaidėjas nekeičia — apie negalėjimą
--     pranešama organizatoriui;
--   * priminimai likus 24 ir 2 valandoms.
-- =============================================================================
BEGIN;

-- -----------------------------------------------------------------------------
-- 1. Kas nustatė laiką
-- -----------------------------------------------------------------------------
-- Pačių žaidėjų sutartas laikas. Organizatoriui laiką pakeitus nebesutampa su
-- scheduled_time, todėl toks mačas laikomas organizatoriaus suplanuotu.
ALTER TABLE public.matches ADD COLUMN IF NOT EXISTS agreed_time timestamptz;
UPDATE public.matches SET agreed_time = scheduled_time
WHERE agreed_time IS NULL AND scheduled_time > now() AND match_date = scheduled_time
  AND proposer_id IS NOT NULL AND status = 'active'
  AND NOT COALESCE(is_proposal_active, false);

CREATE INDEX IF NOT EXISTS idx_matches_open_time
  ON public.matches ((COALESCE(scheduled_time, match_date)))
  WHERE status IN ('pending', 'scheduled', 'active');

CREATE OR REPLACE FUNCTION public.qort_time_label(p_when timestamptz)
RETURNS text
LANGUAGE sql
STABLE
SET search_path = public
AS $$ SELECT to_char(p_when AT TIME ZONE 'Europe/Vilnius', 'MM-DD HH24:MI'); $$;

-- Ar mačo laiką gali keisti patys žaidėjai.
CREATE OR REPLACE FUNCTION public.qort_match_time_flexible(m public.matches)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT (m.match_details ->> 'lobby_id') IS NULL
     AND COALESCE(m.status, 'pending') IN ('pending', 'scheduled', 'active')
     AND (m.tournament_id IS NULL
          OR COALESCE(m.agreed_time = m.scheduled_time, false));
$$;

-- Atšaukimų istorija: ribai ir organizatoriui.
CREATE TABLE IF NOT EXISTS public.match_time_cancellations (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  match_id uuid NOT NULL REFERENCES public.matches (id) ON DELETE CASCADE,
  -- Mačo pusė (komandoje — ją užregistravęs žmogus) ir kas paspaudė.
  player_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
  match_time timestamptz NOT NULL,
  reason text NOT NULL CHECK (reason IN ('illness', 'travel', 'family', 'other', 'not_played')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_match_time_cancellations
  ON public.match_time_cancellations (match_id, player_id);
-- Pasiekiama tik per žemiau esančias funkcijas.
ALTER TABLE public.match_time_cancellations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.match_time_cancellations FROM PUBLIC, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. Laiką žaidėjas keičia tik kvietimu arba atšaukimu
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_guard_match_time()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NOT public.qort_is_client_call()
     OR (OLD.match_details ->> 'lobby_id') IS NOT NULL
     OR public.qort_caller_is_admin()
     OR COALESCE(public.qort_caller_manages_tournament(OLD.tournament_id), false)
     OR COALESCE(public.qort_caller_helps_tournament(OLD.tournament_id), false)
  THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION 'Mačo laiką keiskite kvietimu arba atšaukdami jį programoje'
    USING ERRCODE = '42501';
END;
$$;
DROP TRIGGER IF EXISTS qort_guard_match_time ON public.matches;
CREATE TRIGGER qort_guard_match_time
  BEFORE UPDATE ON public.matches
  FOR EACH ROW
  WHEN (NEW.scheduled_time IS DISTINCT FROM OLD.scheduled_time
        OR NEW.match_date IS DISTINCT FROM OLD.match_date
        OR NEW.agreed_time IS DISTINCT FROM OLD.agreed_time)
  EXECUTE FUNCTION public.qort_guard_match_time();

-- -----------------------------------------------------------------------------
-- 3. Kvietimai: tos pačios funkcijos, papildytos perkėlimu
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
  v_current timestamptz;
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
      WHEN COALESCE(m.scheduled_time, m.match_date) IS NOT NULL
        AND NOT public.qort_match_time_flexible(m) THEN 'has_time'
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

    v_current := COALESCE(m.scheduled_time, m.match_date);
    PERFORM public.qort_close_match_invite(m.id);
    UPDATE public.matches
    SET proposed_date = p_when, proposed_location = v_location,
        proposer_id = v_me, is_proposal_active = true
    WHERE id = m.id;
    INSERT INTO public.match_chat (match_id, user_id, content)
    VALUES (m.id, v_uid, '📅 Pasiūlė laiką: ' || v_label || ' @ ' || v_location);
    PERFORM public.qort_notify_match(
      ARRAY(SELECT p.user_id FROM public.qort_match_people(m) p WHERE p.side <> v_side),
      'match_invite',
      CASE WHEN v_current IS NULL THEN 'Kvietimas žaisti' ELSE 'Siūlo perkelti mačą' END,
      public.qort_match_side_name(m.tournament_id, v_me)
        || CASE WHEN v_current IS NULL THEN ' kviečia žaisti '
                ELSE ' siūlo vietoj ' || public.qort_time_label(v_current) || ' žaisti ' END
        || v_label || ', ' || v_location || '. Priimkite arba atmeskite.'
        || CASE WHEN v_current > now() THEN ' Kol neatsakėte, galioja senas laikas.' ELSE '' END, m);
    v_xp := v_xp + public.qort_grant_invite_xp(v_uid, 'match_invite_sent', m);
    v_sent := v_sent + 1;
  END LOOP;

  RETURN jsonb_build_object('sent', v_sent, 'xp', v_xp, 'skipped', v_skipped);
END;
$$;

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
  v_current timestamptz;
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
     OR (COALESCE(m.scheduled_time, m.match_date) IS NOT NULL
         AND NOT public.qort_match_time_flexible(m))
     OR COALESCE(m.status, 'pending') NOT IN ('pending', 'scheduled', 'active')
     OR public.qort_tournament_is_closed(m.tournament_id) THEN
    RAISE EXCEPTION 'Kvietimas nebegalioja';
  END IF;
  IF p_accept AND m.proposed_date <= now() THEN
    RAISE EXCEPTION 'Pasiūlytas laikas jau praėjo';
  END IF;
  v_current := COALESCE(m.scheduled_time, m.match_date);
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
        || CASE WHEN v_current > now()
                THEN '. Lieka sutartas laikas: ' || public.qort_time_label(v_current) || '.'
                ELSE '. Pasiūlykite kitą laiką.' END, m);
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
      agreed_time = m.proposed_date, location = m.proposed_location, status = 'active',
      -- Perkėlus galioja tik naujai sutarta vieta.
      location_name = CASE WHEN v_current IS NULL THEN m.location_name END,
      venue_name = CASE WHEN v_current IS NULL THEN m.venue_name END,
      is_proposal_active = false, proposed_date = NULL
  WHERE id = m.id;
  PERFORM public.qort_close_match_invite(m.id);
  INSERT INTO public.match_chat (match_id, user_id, content)
  VALUES (m.id, v_uid, '✅ Sutiko su laiku: ' || v_label);

  PERFORM public.qort_notify_match(
    ARRAY(SELECT p.user_id FROM public.qort_match_people(m) p WHERE p.side <> v_side),
    'match_invite_answer', CASE WHEN v_current IS NULL THEN 'Mačas suderintas' ELSE 'Mačas perkeltas' END,
    public.qort_match_side_name(m.tournament_id, v_me) || ' priėmė kvietimą: ' || v_label || '.', m);
  PERFORM public.qort_notify_match(
    ARRAY(SELECT p.user_id FROM public.qort_match_people(m) p
          WHERE p.side = v_side AND p.user_id <> v_uid),
    'match_invite_answer', CASE WHEN v_current IS NULL THEN 'Mačas suderintas' ELSE 'Mačas perkeltas' END,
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
    'current_time', COALESCE(m.scheduled_time, m.match_date),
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
    AND (COALESCE(m.scheduled_time, m.match_date) IS NULL OR public.qort_match_time_flexible(m))
    AND COALESCE(m.status, 'pending') IN ('pending', 'scheduled', 'active')
    AND (m.match_details ->> 'lobby_id') IS NULL
    AND NOT public.qort_tournament_is_closed(m.tournament_id);
$$;

-- -----------------------------------------------------------------------------
-- 4. „Negaliu žaisti“
-- -----------------------------------------------------------------------------
-- p_when — laikas, kurį žmogus matė.
CREATE OR REPLACE FUNCTION public.cancel_match_time(
  p_match_id uuid, p_reason text, p_when timestamptz)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  m public.matches;
  v_side integer;
  v_me uuid;
  v_other uuid;
  v_time timestamptz;
  v_owner uuid;
  v_why text := CASE p_reason
    WHEN 'illness' THEN 'liga' WHEN 'travel' THEN 'kelionė'
    WHEN 'family' THEN 'šeimos aplinkybės' WHEN 'other' THEN 'kita priežastis'
    WHEN 'not_played' THEN 'mačas neįvyko' END;
  v_text text;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Reikia prisijungti' USING ERRCODE = '42501';
  END IF;
  IF v_why IS NULL THEN
    RAISE EXCEPTION 'Nurodykite priežastį';
  END IF;
  SELECT * INTO m FROM public.matches WHERE id = p_match_id;
  PERFORM pg_advisory_xact_lock(hashtextextended('invite:' || x.id, 0))
  FROM (SELECT DISTINCT p.id FROM (VALUES (m.player1_id), (m.player2_id)) AS p(id)
        WHERE p.id IS NOT NULL ORDER BY 1) x;
  SELECT * INTO m FROM public.matches WHERE id = p_match_id FOR UPDATE;

  SELECT p.side INTO v_side FROM public.qort_match_people(m) p
  WHERE p.user_id = v_uid AND p.can_decide ORDER BY p.side LIMIT 1;
  IF v_side IS NULL OR (m.match_details ->> 'lobby_id') IS NOT NULL THEN
    RAISE EXCEPTION 'Atšaukti gali tik mačo žaidėjas arba komandos kapitonas'
      USING ERRCODE = '42501';
  END IF;
  v_time := COALESCE(m.scheduled_time, m.match_date);
  IF v_time IS NULL OR v_time IS DISTINCT FROM p_when THEN
    RAISE EXCEPTION 'Mačo laikas jau pakeistas. Atnaujinkite ekraną.';
  END IF;
  IF COALESCE(m.status, 'pending') NOT IN ('pending', 'scheduled', 'active')
     OR public.qort_tournament_is_closed(m.tournament_id) THEN
    RAISE EXCEPTION 'Mačas jau baigtas';
  END IF;
  IF (p_reason = 'not_played') <> (v_time <= now()) THEN
    RAISE EXCEPTION '%', CASE WHEN v_time <= now()
      THEN 'Mačo laikas jau praėjo' ELSE 'Mačo laikas dar neatėjo' END;
  END IF;
  v_me := CASE v_side WHEN 1 THEN m.player1_id ELSE m.player2_id END;
  v_other := CASE v_side WHEN 1 THEN m.player2_id ELSE m.player1_id END;
  SELECT t.owner_id INTO v_owner FROM public.tournaments t WHERE t.id = m.tournament_id;

  -- Laikas skirtas organizatoriaus: jis ir nusprendžia.
  IF NOT public.qort_match_time_flexible(m) THEN
    IF EXISTS (SELECT 1 FROM public.match_time_cancellations c
               WHERE c.match_id = m.id AND c.player_id = v_me AND c.match_time = v_time) THEN
      RAISE EXCEPTION 'Organizatoriui jau pranešta';
    END IF;
    INSERT INTO public.match_time_cancellations (match_id, player_id, user_id, match_time, reason)
    VALUES (m.id, v_me, v_uid, v_time, p_reason);
    PERFORM public.qort_notify_match(ARRAY[v_owner], 'match_absence',
      CASE p_reason WHEN 'not_played' THEN 'Mačas neįvyko' ELSE 'Dalyvis negali žaisti' END,
      public.qort_match_side_name(m.tournament_id, v_me) || ' – '
        || public.qort_match_side_name(m.tournament_id, v_other) || ', '
        || public.qort_time_label(v_time) || '. Pranešė '
        || public.qort_match_side_name(m.tournament_id, v_me) || ': ' || v_why
        || '. Paskirkite kitą laiką arba nuspręskite dėl rezultato.', m);
    RETURN jsonb_build_object('state', 'reported');
  END IF;

  IF m.tournament_id IS NOT NULL AND v_time > now()
     AND (SELECT count(*) FROM public.match_time_cancellations c
          WHERE c.match_id = m.id AND c.player_id = v_me AND c.reason <> 'not_played') >= 2 THEN
    RAISE EXCEPTION 'Šį mačą jau atšaukėte 2 kartus. Pasiūlykite varžovui kitą laiką arba kreipkitės į organizatorių.';
  END IF;

  UPDATE public.matches
  SET scheduled_time = NULL, match_date = NULL, agreed_time = NULL,
      location = NULL, location_name = NULL, venue_name = NULL,
      -- Priimtas kopėčių iššūkis lieka priimtas.
      status = CASE WHEN m.stage = 'ladder' AND m.tournament_id IS NOT NULL
                    THEN 'active' ELSE 'pending' END,
      is_proposal_active = false, proposed_date = NULL
  WHERE id = m.id;
  PERFORM public.qort_close_match_invite(m.id);
  INSERT INTO public.match_time_cancellations (match_id, player_id, user_id, match_time, reason)
  VALUES (m.id, v_me, v_uid, v_time, p_reason);

  v_text := CASE p_reason
    WHEN 'not_played' THEN public.qort_match_side_name(m.tournament_id, v_me)
      || ' pranešė, kad mačas ' || public.qort_time_label(v_time) || ' neįvyko.'
    ELSE public.qort_match_side_name(m.tournament_id, v_me) || ' negali žaisti '
      || public.qort_time_label(v_time) || ' (' || v_why || ').' END;
  INSERT INTO public.match_chat (match_id, user_id, content)
  VALUES (m.id, v_uid, '⚠️ ' || v_text);
  PERFORM public.qort_notify_match(
    ARRAY(SELECT p.user_id FROM public.qort_match_people(m) p WHERE p.user_id <> v_uid),
    'match_cancelled', CASE p_reason WHEN 'not_played' THEN 'Mačas neįvyko' ELSE 'Mačas atšauktas' END,
    v_text || ' Suderinkite naują laiką'
      || COALESCE(' iki ' || to_char(NULLIF(GREATEST(
           public.qort_match_deadline(m.tournament_id, m.stage),
           (now() AT TIME ZONE 'Europe/Vilnius')::date - 1),
           (now() AT TIME ZONE 'Europe/Vilnius')::date - 1), 'MM-DD'), '') || '.', m);
  -- Vėlyvą atšaukimą mato ir organizatorius.
  IF v_owner IS NOT NULL AND v_time < now() + interval '24 hours'
     AND NOT EXISTS (SELECT 1 FROM public.qort_match_people(m) p WHERE p.user_id = v_owner) THEN
    PERFORM public.qort_notify_match(ARRAY[v_owner], 'match_absence',
      CASE p_reason WHEN 'not_played' THEN 'Mačas neįvyko' ELSE 'Mačas atšauktas paskutinę parą' END,
      v_text || ' Varžovas: ' || public.qort_match_side_name(m.tournament_id, v_other)
        || '. Naują laiką jie derinasi patys.', m);
  END IF;
  RETURN jsonb_build_object('state', 'cancelled');
END;
$$;

-- -----------------------------------------------------------------------------
-- 5. Priminimai likus 24 ir 2 valandoms
-- -----------------------------------------------------------------------------
-- Kas 5 min. Valandos langas atlaiko trumpą sutrikimą, o ką tik sutartam mačui
-- pavėluoto priminimo nesiunčia. Kai tą dieną žaidžiama daugiau mačų, primenama
-- tik apie pirmą.
CREATE OR REPLACE FUNCTION public.qort_send_match_reminders()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count integer;
BEGIN
  WITH due AS (
    SELECT q AS m, COALESCE(q.scheduled_time, q.match_date) AS at, h.hours
    FROM public.matches q
    CROSS JOIN (VALUES (24), (2)) AS h(hours)
    WHERE q.status IN ('pending', 'scheduled', 'active')
      AND COALESCE(q.scheduled_time, q.match_date) > now() + make_interval(hours => h.hours - 1)
      AND COALESCE(q.scheduled_time, q.match_date) <= now() + make_interval(hours => h.hours)
      AND q.player1_id IS NOT NULL AND q.player2_id IS NOT NULL
      AND (q.match_details ->> 'lobby_id') IS NULL
      AND NOT (q.stage = 'ladder' AND q.tournament_id IS NOT NULL AND q.status = 'pending')
      AND NOT COALESCE(public.qort_tournament_is_closed(q.tournament_id), false)
  ), target AS (
    SELECT DISTINCT ON (p.user_id, d.hours) p.user_id, d.hours, d.at, d.m,
           CASE p.side WHEN 1 THEN (d.m).player2_id ELSE (d.m).player1_id END AS opponent,
           concat_ws(':', (d.m).id, extract(epoch FROM d.at)::bigint, d.hours) AS key
    FROM due d CROSS JOIN LATERAL public.qort_match_people(d.m) p
    ORDER BY p.user_id, d.hours, d.at
  )
  INSERT INTO public.user_notifications (user_id, type, title, body, payload)
  SELECT t.user_id, 'match_reminder',
         CASE t.hours WHEN 24 THEN 'Mačas po paros' ELSE 'Mačas po 2 valandų' END,
         COALESCE('Turnyras „' || tr.name || '“. ', '')
           || public.qort_time_label(t.at)
           || COALESCE(', ' || NULLIF(concat_ws(', ',
                NULLIF(btrim((t.m).location_name), ''), NULLIF(btrim((t.m).location), ''),
                COALESCE(NULLIF(btrim(tr.venue_type), ''), 'Aikštelė') || ' '
                  || NULLIF(btrim((t.m).venue_name), '')), ''), '')
           || '. Varžovas: ' || public.qort_match_side_name((t.m).tournament_id, t.opponent) || '.'
           || CASE t.hours WHEN 24 THEN ' Jei negalite, perkelkite arba atšaukite programoje.' ELSE '' END,
         jsonb_strip_nulls(jsonb_build_object(
           'tournament_id', (t.m).tournament_id, 'match_id', (t.m).id, 'key', t.key))
  FROM target t
  JOIN auth.users au ON au.id = t.user_id
  LEFT JOIN public.tournaments tr ON tr.id = (t.m).tournament_id
  -- Ankstesnis tos pačios dienos (arba 3 val.) mačas jau turėjo priminimą.
  WHERE NOT EXISTS (
      SELECT 1 FROM public.matches e
      WHERE t.user_id IN (e.player1_id, e.player2_id) AND e.id <> (t.m).id
        AND e.status IN ('pending', 'scheduled', 'active', 'played_waiting', 'completed')
        AND (e.match_details ->> 'lobby_id') IS NULL
        AND COALESCE(e.scheduled_time, e.match_date) < t.at
        AND COALESCE(e.scheduled_time, e.match_date) >= CASE t.hours
          WHEN 24 THEN date_trunc('day', t.at AT TIME ZONE 'Europe/Vilnius') AT TIME ZONE 'Europe/Vilnius'
          ELSE t.at - interval '3 hours' END)
    AND NOT EXISTS (
      SELECT 1 FROM public.user_notifications n
      WHERE n.user_id = t.user_id AND n.type = 'match_reminder'
        AND n.payload ->> 'key' = t.key);
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

SELECT cron.schedule('qort_match_reminders', '*/5 * * * *',
                     'SELECT public.qort_send_match_reminders();');

-- -----------------------------------------------------------------------------
-- 6. Teisės
-- -----------------------------------------------------------------------------
REVOKE EXECUTE ON FUNCTION
  public.qort_time_label(timestamptz),
  public.qort_match_time_flexible(public.matches),
  public.qort_send_match_reminders()
FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.cancel_match_time(uuid, text, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_match_time(uuid, text, timestamptz) TO authenticated;

COMMIT;
