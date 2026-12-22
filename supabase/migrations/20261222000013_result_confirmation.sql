-- Rezultato patvirtinimas, kai jį veda patys dalyviai:
--   * varžovas iškart gauna pranešimą, kad reikia patvirtinti;
--   * per etapo nustatytą laiką nepatvirtintas rezultatas užskaitomas (cron);
--   * po to turnyro rezultato žaidėjai skųsti nebegali, organizatorius taisyti gali;
--   * pats savo rezultato žaidėjas patvirtinti negali.
BEGIN;

-- Mačo etapas iš turnyro nustatymų. Piramidės iššūkiai etapo id neturi.
CREATE OR REPLACE FUNCTION public.qort_match_stage(p_tournament_id uuid, p_stage text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
  SELECT s
  FROM public.tournaments t,
       jsonb_array_elements(CASE jsonb_typeof(t.stages_config)
         WHEN 'array' THEN t.stages_config
         WHEN 'object' THEN jsonb_build_array(t.stages_config)
         ELSE '[]'::jsonb END) s
  WHERE t.id = p_tournament_id
    AND (s ->> 'id' = p_stage
         OR (p_stage = 'ladder' AND (s ->> 'format' LIKE '%Ladder%'
                                     OR s ->> 'format' LIKE '%Piramidė%')))
  LIMIT 1;
$$;

-- Turi sutapti su Dart MatchConstants.confirmationTimeoutFor.
CREATE OR REPLACE FUNCTION public.qort_match_confirm_timeout(m public.matches)
RETURNS interval LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
  SELECT CASE
    WHEN public.qort_is_friendly_match(m.tournament_id, m.match_details)
      THEN public.qort_friendly_confirm_timeout()
    WHEN m.tournament_id IS NULL THEN interval '1 hour'
    ELSE make_interval(mins => LEAST(GREATEST(COALESCE(public.qort_try_int(
           public.qort_match_stage(m.tournament_id, m.stage) ->> 'confirm_minutes'), 60), 5), 10080))
  END;
$$;

CREATE OR REPLACE FUNCTION public.qort_match_confirm_deadline(m public.matches)
RETURNS timestamptz LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
  SELECT CASE
    -- Pažadėtas terminas nesikeičia, net jei vėliau pakeičiamas etapo nustatymas.
    WHEN m.tournament_id IS NOT NULL AND m.match_details ->> 'confirm_until' IS NOT NULL
      THEN (m.match_details ->> 'confirm_until')::timestamptz
    ELSE CASE WHEN public.qort_is_friendly_match(m.tournament_id, m.match_details)
                OR m.tournament_id IS NOT NULL
      THEN COALESCE(m.submitted_at, (m.match_details ->> 'score_entered_at')::timestamptz, m.updated_at)
      ELSE COALESCE((m.match_details ->> 'score_entered_at')::timestamptz, m.submitted_at, m.updated_at)
    END + public.qort_match_confirm_timeout(m)
  END;
$$;

-- Pagrindinis programėlės puslapis įvedusįjį rašė tik į match_details.
CREATE OR REPLACE FUNCTION public.qort_match_submitter(m public.matches)
RETURNS uuid LANGUAGE sql IMMUTABLE SET search_path TO 'public'
AS $$
  SELECT COALESCE(m.submitter_id,
    CASE WHEN (m.match_details ->> 'entered_by') ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
         THEN (m.match_details ->> 'entered_by')::uuid END);
$$;

CREATE OR REPLACE FUNCTION public.qort_match_tie_allowed(m public.matches)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$
  SELECT m.group_name IS NOT NULL
     AND COALESCE(public.qort_match_stage(m.tournament_id, m.stage) ->> 'allow_ties', '') = 'true'
     AND COALESCE(m.match_details ->> 'is_no_score', '') <> 'true';
$$;

CREATE OR REPLACE FUNCTION public.qort_guard_tournament_player_update(
  p_old public.matches, p_new public.matches
) RETURNS public.matches
LANGUAGE plpgsql SET search_path TO 'public'
AS $$
DECLARE
  n public.matches := p_new;
  v_uid uuid := auth.uid();
  v_s1 integer := public.qort_try_int(p_new.score_p1);
  v_s2 integer := public.qort_try_int(p_new.score_p2);
  v_winner uuid;
  v_keep jsonb;
  v_changed boolean :=
       p_new.score_p1 IS DISTINCT FROM p_old.score_p1
    OR p_new.score_p2 IS DISTINCT FROM p_old.score_p2
    OR p_new.winner_id IS DISTINCT FROM p_old.winner_id;
BEGIN
  -- Žaidėjas nekeičia, kas su kuo ir kur žaidžia. Išimtis — laukianti vieta,
  -- į kurią patenka ankstesnio mačo laimėtojas.
  n.tournament_id := p_old.tournament_id;
  n.division := p_old.division;
  n.stage := p_old.stage;
  n.group_name := p_old.group_name;
  n.round := p_old.round;
  n.match_num := p_old.match_num;
  n.bracket_type := p_old.bracket_type;
  IF p_old.player1_id IS NOT NULL OR NOT public.qort_is_bracket_advancer(
       p_old.tournament_id, p_old.stage, p_old.round, n.player1_id) THEN
    n.player1_id := p_old.player1_id;
  END IF;
  IF p_old.player2_id IS NOT NULL OR NOT public.qort_is_bracket_advancer(
       p_old.tournament_id, p_old.stage, p_old.round, n.player2_id) THEN
    n.player2_id := p_old.player2_id;
  END IF;
  n.match_details := n.match_details
    - ARRAY['lobby_id', 'team1_players', 'team2_players', 'auto_confirmed', 'confirm_until'];

  -- Ginčo laukai — tik per submit_match_dispute.
  n.dispute_reason := p_old.dispute_reason;
  n.dispute_created_at := p_old.dispute_created_at;
  n.dispute_by_user_id := p_old.dispute_by_user_id;
  n.submitter_id := p_old.submitter_id;
  n.submitted_at := p_old.submitted_at;
  n.completed_at := p_old.completed_at;

  IF COALESCE(p_old.status, '') IN ('completed', 'disputed') THEN
    IF n.status IS DISTINCT FROM p_old.status OR v_changed THEN
      RAISE EXCEPTION 'Rezultatas galutinis: jį keisti gali tik organizatorius'
        USING ERRCODE = '42501';
    END IF;
    n.match_details := p_old.match_details;
    RETURN n;
  END IF;

  IF n.status = 'played_waiting' AND p_old.status IS DISTINCT FROM 'played_waiting' THEN
    IF COALESCE(public.qort_match_stage(p_old.tournament_id, p_old.stage)
                ->> 'scheduling_type', '') LIKE 'Organizatorius%' THEN
      RAISE EXCEPTION 'Šiame etape rezultatą įveda organizatorius' USING ERRCODE = '42501';
    END IF;
    IF p_old.player1_id IS NULL OR p_old.player2_id IS NULL
       OR v_s1 IS NULL OR v_s2 IS NULL OR v_s1 < 0 OR v_s2 < 0 THEN
      RAISE EXCEPTION 'Rezultatas neįvestas' USING ERRCODE = '42501';
    END IF;
    IF v_s1 = v_s2 AND NOT public.qort_match_tie_allowed(n) THEN
      RAISE EXCEPTION 'Šiame etape lygiosios negalimos' USING ERRCODE = '42501';
    END IF;
    n.winner_id := NULL;
    n.submitter_id := v_uid;
    n.submitted_at := now();
    -- Mačo pavadinimas (pvz. „Dėl 3 vietos“) lieka.
    n.match_details := COALESCE(p_old.match_details, '{}'::jsonb)
      || COALESCE(n.match_details, '{}'::jsonb)
      || jsonb_build_object(
           'entered_by', v_uid,
           'score_entered_at', to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
           'confirm_until', to_char((now() + public.qort_match_confirm_timeout(p_old)) AT TIME ZONE 'UTC',
                                    'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'));
    RETURN n;
  END IF;

  IF p_old.status = 'played_waiting' THEN
    IF n.status = 'played_waiting' THEN
      IF v_changed THEN
        RAISE EXCEPTION 'Rezultatas jau įvestas' USING ERRCODE = '42501';
      END IF;
      n.match_details := p_old.match_details;
      RETURN n;
    END IF;
    IF n.status IS DISTINCT FROM 'completed' THEN
      RAISE EXCEPTION 'Rezultatą galima tik patvirtinti arba apskųsti' USING ERRCODE = '42501';
    END IF;
    IF public.qort_match_submitter(p_old) IS NOT DISTINCT FROM v_uid
       AND now() < public.qort_match_confirm_deadline(p_old) THEN
      RAISE EXCEPTION 'Rezultatą turi patvirtinti varžovas' USING ERRCODE = '42501';
    END IF;
    v_winner := CASE WHEN v_s1 > v_s2 THEN p_old.player1_id
                     WHEN v_s2 > v_s1 THEN p_old.player2_id END;
    IF n.score_p1 IS DISTINCT FROM p_old.score_p1
       OR n.score_p2 IS DISTINCT FROM p_old.score_p2
       OR n.winner_id IS DISTINCT FROM v_winner THEN
      RAISE EXCEPTION 'Patvirtinamas rezultatas turi sutapti su įvestu' USING ERRCODE = '42501';
    END IF;
    n.completed_at := now();
    SELECT COALESCE(jsonb_object_agg(k, p_old.match_details -> k), '{}'::jsonb) INTO v_keep
    FROM unnest(ARRAY['entered_by', 'score_entered_at', 'confirm_until', 'score_str', 'is_no_score']) k
    WHERE p_old.match_details ? k;
    n.match_details := COALESCE(n.match_details, '{}'::jsonb) || v_keep;
    RETURN n;
  END IF;

  -- Dar nežaistas mačas: laikas, priėmimas, atmetimas — be rezultato.
  IF n.status IN ('completed', 'disputed') OR v_changed THEN
    RAISE EXCEPTION 'Pirma įveskite rezultatą, tada jį patvirtins varžovas'
      USING ERRCODE = '42501';
  END IF;
  RETURN n;
END;
$$;

CREATE OR REPLACE FUNCTION public.qort_guard_match_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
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
    -- Turnyro mačą žaidėjas keičia tik pagal patvirtinimo taisykles.
    IF OLD.tournament_id IS NOT NULL
       AND (OLD.match_details ->> 'lobby_id') IS NULL
       AND NOT public.qort_caller_is_admin()
       AND NOT COALESCE(public.qort_caller_manages_tournament(OLD.tournament_id), false)
    THEN
      RETURN public.qort_guard_tournament_player_update(OLD, NEW);
    END IF;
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
$function$;

CREATE OR REPLACE FUNCTION public.submit_match_dispute(p_match_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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

    -- Skųsti galima tik kol laukiama patvirtinimo. Vėliau rezultatas galutinis.
    IF m.status IS DISTINCT FROM 'played_waiting'
       OR now() >= public.qort_match_confirm_deadline(m) THEN
      RAISE EXCEPTION 'Laikas skųsti baigėsi: rezultatas užskaitytas';
    END IF;
    IF public.qort_match_submitter(m) = auth.uid() THEN
      RAISE EXCEPTION 'Savo įvesto rezultato skųsti negalima';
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
$function$;

CREATE OR REPLACE FUNCTION public.auto_complete_stale_matches()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE
  r public.matches;
  v_s1 integer;
  v_s2 integer;
  v_winner uuid;
BEGIN
  FOR r IN
    SELECT * FROM public.matches WHERE status = 'played_waiting'
    FOR UPDATE SKIP LOCKED
  LOOP
    BEGIN
      IF COALESCE(public.qort_match_confirm_deadline(r) > now(), true) THEN
        CONTINUE;
      END IF;
      v_s1 := public.qort_try_int(r.score_p1);
      v_s2 := public.qort_try_int(r.score_p2);
      v_winner := CASE WHEN v_s1 > v_s2 THEN r.player1_id
                       WHEN v_s2 > v_s1 THEN r.player2_id END;
      IF r.tournament_id IS NOT NULL THEN
        -- Neleistinas lygiąsias sprendžia organizatorius.
        IF v_winner IS NULL AND NOT public.qort_match_tie_allowed(r) THEN
          CONTINUE;
        END IF;
      ELSE
        v_winner := COALESCE(r.winner_id, v_winner);
      END IF;
      UPDATE public.matches
      SET status = 'completed',
          winner_id = v_winner,
          completed_at = COALESCE(completed_at, now()),
          match_details = COALESCE(match_details, '{}'::jsonb)
                          || '{"auto_confirmed": true}'::jsonb
      WHERE id = r.id;
    EXCEPTION WHEN OTHERS THEN
      -- Vienas netvarkingas mačas nesustabdo kitų.
      RAISE WARNING 'auto_complete %: %', r.id, SQLERRM;
    END;
  END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION public.qort_notify_result_confirm()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
DECLARE
  v_from uuid := public.qort_match_submitter(NEW);
  v_to uuid;
  v_where text;
  v_name text;
  v_sets text := NULLIF(btrim(NEW.match_details ->> 'score_str'), '');
BEGIN
  IF OLD.status = 'played_waiting' THEN
    -- Patvirtinta, apskųsta ar užskaityta: veiksmo nebereikia.
    UPDATE public.user_notifications SET read_at = now()
    WHERE type = 'result_confirm' AND read_at IS NULL
      AND user_id IN (NEW.player1_id, NEW.player2_id)
      AND payload ->> 'match_id' = NEW.id::text;
    RETURN NULL;
  END IF;

  v_to := CASE v_from WHEN NEW.player1_id THEN NEW.player2_id
                      WHEN NEW.player2_id THEN NEW.player1_id END;
  IF v_to IS NULL OR (NEW.match_details ->> 'lobby_id') IS NOT NULL
     OR NOT EXISTS (SELECT 1 FROM auth.users WHERE id = v_to) THEN
    RETURN NULL;
  END IF;

  SELECT 'Turnyras „' || t.name || '“. ' INTO v_where
  FROM public.tournaments t WHERE t.id = NEW.tournament_id;
  SELECT COALESCE(
    (SELECT NULLIF(btrim(tp.team_name), '') FROM public.tournament_participants tp
     WHERE tp.tournament_id = NEW.tournament_id AND tp.user_id = v_from LIMIT 1),
    (SELECT COALESCE(NULLIF(btrim(p.nickname), ''), NULLIF(btrim(p.name), ''))
     FROM public.profiles p WHERE p.id = v_from),
    'Varžovas') INTO v_name;

  INSERT INTO public.user_notifications (user_id, type, title, body, payload)
  VALUES (
    v_to, 'result_confirm', 'Patvirtinkite rezultatą',
    COALESCE(v_where, '') || v_name || ' įvedė jūsų mačo rezultatą'
      || COALESCE(': ' || v_sets, '')
      || '. Patvirtinkite arba apskųskite iki '
      || to_char(public.qort_match_confirm_deadline(NEW) AT TIME ZONE 'Europe/Vilnius', 'MM-DD HH24:MI')
      || CASE WHEN NEW.tournament_id IS NULL
           THEN '. Vėliau rezultatas bus užskaitytas automatiškai.'
           ELSE '. Vėliau rezultatas bus užskaitytas ir apskųsti nebegalėsite.' END,
    jsonb_strip_nulls(jsonb_build_object(
      'tournament_id', NEW.tournament_id, 'match_id', NEW.id)));
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  -- Rezultato įvedimas svarbesnis už pranešimą.
  RAISE WARNING 'result_confirm %: %', NEW.id, SQLERRM;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS qort_notify_result_confirm ON public.matches;
CREATE TRIGGER qort_notify_result_confirm
AFTER UPDATE OF status ON public.matches
FOR EACH ROW
WHEN (OLD.status IS DISTINCT FROM NEW.status
      AND (NEW.status = 'played_waiting' OR OLD.status = 'played_waiting'))
EXECUTE FUNCTION public.qort_notify_result_confirm();

REVOKE ALL ON FUNCTION public.qort_match_stage(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qort_match_stage(uuid, text) TO authenticated;
REVOKE ALL ON FUNCTION public.auto_complete_stale_matches() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.qort_notify_result_confirm() FROM PUBLIC, anon, authenticated;

-- Varpelis atsinaujina iškart (RLS: kiekvienas mato tik savo).
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_publication_tables
                 WHERE pubname = 'supabase_realtime' AND schemaname = 'public'
                   AND tablename = 'user_notifications') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.user_notifications;
  END IF;
END $$;

SELECT cron.schedule('qort_auto_complete_matches', '* * * * *',
                     'SELECT public.auto_complete_stale_matches();');

COMMIT;
