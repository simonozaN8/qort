-- =============================================================================
-- QORT: Besikeičiančios poros — žaidžiantis organizatorius ir turnyro eiga
--   Savo grupės rezultatą organizatorius veda kaip žaidėjas: kiti patvirtina
--   arba apskundžia. Kitų grupių rezultatus jis tvarko kaip iki šiol.
-- =============================================================================
BEGIN;

CREATE OR REPLACE FUNCTION public.rotation_submit(p_meeting uuid, p_scores jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  m public.rotation_meetings;
  v_stage jsonb;
  v_member boolean;
  v_staff boolean;
  v_control boolean;
  v_games jsonb := '[]'::jsonb;
  v_score jsonb;
  v_played integer := 0;
  i integer;
BEGIN
  SELECT * INTO m FROM public.rotation_meetings WHERE id = p_meeting FOR UPDATE;
  v_member := EXISTS (SELECT 1 FROM public.rotation_players p
                      WHERE p.meeting_id = m.id AND p.user_id = v_uid);
  -- Savo grupėje organizatorius ir padėjėjas yra tik žaidėjai.
  v_staff := COALESCE(public.qort_caller_manages_tournament(m.tournament_id), false)
    OR COALESCE(public.qort_caller_helps_tournament(m.tournament_id), false);
  v_control := v_staff AND NOT v_member;
  IF v_uid IS NULL OR m.id IS NULL OR NOT (v_member OR v_control) THEN
    RAISE EXCEPTION 'Rezultatą įveda grupės žaidėjai arba organizatorius' USING ERRCODE = '42501';
  END IF;
  IF public.qort_tournament_is_closed(m.tournament_id) THEN
    RAISE EXCEPTION 'Turnyras jau baigtas';
  END IF;
  v_stage := public.qort_match_stage(m.tournament_id, m.stage);
  IF NOT v_control THEN
    IF NOT v_staff AND COALESCE(v_stage ->> 'scheduling_type', '') LIKE 'Organizatorius%' THEN
      RAISE EXCEPTION 'Šiame etape rezultatą įveda organizatorius' USING ERRCODE = '42501';
    END IF;
    -- Ginčą savo grupėje jis sprendžia pasiūlydamas kitą rezultatą, kurį vėl
    -- tvirtina kiti.
    IF m.status <> 'open' AND NOT (v_staff AND m.status = 'disputed') THEN
      IF v_staff AND m.status = 'completed' THEN
        RAISE EXCEPTION 'Savo grupės užskaityto rezultato keisti negalite';
      END IF;
      RAISE EXCEPTION 'Rezultatas jau įvestas';
    END IF;
  END IF;

  IF jsonb_typeof(p_scores) IS DISTINCT FROM 'array'
     OR jsonb_array_length(p_scores) <> jsonb_array_length(m.games) THEN
    RAISE EXCEPTION 'Rezultatas neįvestas';
  END IF;
  FOR i IN 0 .. jsonb_array_length(m.games) - 1 LOOP
    v_score := p_scores -> i;
    IF jsonb_typeof(v_score) = 'null' THEN
      v_score := NULL;
    ELSIF jsonb_typeof(v_score) IS DISTINCT FROM 'array' OR jsonb_array_length(v_score) <> 2
       OR (v_score ->> 0) !~ '^\d{1,2}$' OR (v_score ->> 1) !~ '^\d{1,2}$' THEN
      RAISE EXCEPTION 'Taškai turi būti skaičiai nuo 0 iki 99';
    ELSE
      v_score := jsonb_build_array((v_score ->> 0)::integer, (v_score ->> 1)::integer);
      IF v_score = '[0, 0]'::jsonb THEN
        RAISE EXCEPTION 'Nesužaistą mačą palikite tuščią';
      END IF;
      v_played := v_played + 1;
    END IF;
    v_games := v_games || jsonb_set(m.games -> i, '{s}', COALESCE(v_score, 'null'::jsonb));
  END LOOP;
  IF v_played = 0 THEN
    RAISE EXCEPTION 'Įveskite bent vieno mačo rezultatą';
  END IF;

  UPDATE public.rotation_meetings SET games = v_games, submitted_by = v_uid WHERE id = m.id;
  UPDATE public.rotation_players SET confirmed = (user_id = v_uid) WHERE meeting_id = m.id;
  IF v_control THEN
    PERFORM public.qort_rotation_complete(m.id);
    RETURN jsonb_build_object('state', 'completed');
  END IF;

  UPDATE public.rotation_meetings
  SET status = 'waiting', dispute_by = NULL, dispute_reason = NULL,
      confirm_until = now() + make_interval(mins => LEAST(GREATEST(COALESCE(
        public.qort_try_int(v_stage ->> 'confirm_minutes'), 60), 5), 10080))
  WHERE id = m.id RETURNING * INTO m;
  PERFORM public.qort_rotation_close_proposal(m.id);
  PERFORM public.qort_rotation_notify(public.qort_rotation_others(m.id, v_uid), 'rotation_confirm',
    'Patvirtinkite rezultatą',
    public.qort_match_side_name(m.tournament_id, v_uid) || ' įvedė jūsų grupės rezultatus. '
      || 'Patvirtinkite arba apskųskite iki ' || public.qort_time_label(m.confirm_until)
      || '. Vėliau jie bus užskaityti ir apskųsti nebegalėsite.', m);
  RETURN jsonb_build_object('state', 'waiting');
END;
$$;

-- Kai organizatorius pats žaidžia grupėje, apie ginčą sužino ir padėjėjai, kurie
-- joje nežaidžia: jie gali nuspręsti.
CREATE OR REPLACE FUNCTION public.rotation_dispute(p_meeting uuid, p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_reason text := left(btrim(COALESCE(p_reason, '')), 500);
  m public.rotation_meetings := public.qort_rotation_mine(p_meeting);
BEGIN
  IF char_length(v_reason) < 10 THEN
    RAISE EXCEPTION 'Aprašykite, kas negerai (bent 10 ženklų)';
  END IF;
  IF m.status <> 'waiting' OR now() >= m.confirm_until THEN
    RAISE EXCEPTION 'Laikas skųsti baigėsi: rezultatas užskaitytas';
  END IF;
  IF m.submitted_by = auth.uid() THEN
    RAISE EXCEPTION 'Savo įvesto rezultato skųsti negalima';
  END IF;
  UPDATE public.rotation_meetings
  SET status = 'disputed', dispute_by = auth.uid(), dispute_reason = v_reason WHERE id = m.id;
  UPDATE public.user_notifications SET read_at = now()
  WHERE type = 'rotation_confirm' AND read_at IS NULL AND payload ->> 'meeting_id' = m.id::text;
  PERFORM public.qort_rotation_notify(
    ARRAY(SELECT t.owner_id FROM public.tournaments t
          WHERE t.id = m.tournament_id AND t.owner_id <> auth.uid()
          UNION
          SELECT h.user_id FROM public.tournament_helpers h
          WHERE h.tournament_id = m.tournament_id
            AND EXISTS (SELECT 1 FROM public.tournaments t
                        JOIN public.rotation_players p ON p.user_id = t.owner_id
                        WHERE t.id = m.tournament_id AND p.meeting_id = m.id)
            AND NOT EXISTS (SELECT 1 FROM public.rotation_players p
                            WHERE p.meeting_id = m.id AND p.user_id = h.user_id)),
    'match_dispute', 'Naujas ginčas turnyre',
    public.qort_match_side_name(m.tournament_id, auth.uid()) || ': ' || v_reason, m);
END;
$$;

-- Kiek ratų baigta mano turnyruose: {"turnyro id": {"done": 1, "rounds": 2}}.
-- Praėję ratai laikomi baigtais ir tada, kai kuri nors grupė nesužaidė.
CREATE OR REPLACE FUNCTION public.my_rotation_progress()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  WITH stages AS (
    SELECT m.tournament_id, m.stage, max(m.round) AS round
    FROM public.rotation_meetings m
    WHERE m.tournament_id IN (SELECT tp.tournament_id FROM public.tournament_participants tp
                              WHERE tp.user_id = auth.uid())
    GROUP BY 1, 2
  ), progress AS (
    SELECT s.tournament_id,
           s.round - CASE WHEN EXISTS (
             SELECT 1 FROM public.rotation_meetings m
             WHERE m.tournament_id = s.tournament_id AND m.stage = s.stage AND m.round = s.round
               AND m.status IN ('open', 'waiting', 'disputed')) THEN 1 ELSE 0 END AS done,
           GREATEST(s.round, public.qort_rotation_setting(
             public.qort_match_stage(s.tournament_id, s.stage), 'rounds')) AS rounds
    FROM stages s
  )
  SELECT COALESCE(jsonb_object_agg(q.tournament_id,
           jsonb_build_object('done', q.done, 'rounds', q.rounds)), '{}'::jsonb)
  FROM (SELECT p.tournament_id, sum(p.done) AS done, sum(p.rounds) AS rounds
        FROM progress p GROUP BY 1) q;
$$;
REVOKE EXECUTE ON FUNCTION public.my_rotation_progress() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_rotation_progress() TO authenticated;

COMMIT;
