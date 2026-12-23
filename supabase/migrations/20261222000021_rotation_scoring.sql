-- =============================================================================
-- QORT: Besikeičiančios poros — taškais arba setais
--   Organizatorius etape pasirenka: rezultatas yra vienas skaičius (16:8) arba
--   setai pagal sporto taisykles (6:4, 3:6, 10:7). Žaidžiant taškais vietą lemia
--   taškų vidurkis, žaidžiant setais — laimėtų mačų dalis, tada setų ir geimų
--   (arba taškų) skirtumas.
-- =============================================================================
BEGIN;

-- Etapo skaičiavimo taisyklės su numatytomis reikšmėmis.
CREATE OR REPLACE FUNCTION public.qort_rotation_scoring(p_stage jsonb)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public
AS $$
  SELECT CASE WHEN p_stage ->> 'scoring' = 'sets' THEN jsonb_build_object(
    'scoring', 'sets',
    'sets_to_win', LEAST(GREATEST(COALESCE(public.qort_try_int(p_stage ->> 'sets_to_win'), 1), 1), 3),
    'set_to', LEAST(GREATEST(COALESCE(public.qort_try_int(p_stage ->> 'set_to'), 6), 1), 99),
    'last_set_to', LEAST(GREATEST(COALESCE(public.qort_try_int(p_stage ->> 'last_set_to'), 0), 0), 99),
    'set_unit', CASE WHEN p_stage ->> 'set_unit' = 'points' THEN 'points' ELSE 'games' END)
  ELSE jsonb_build_object(
    'scoring', 'points',
    'points_end', CASE WHEN p_stage ->> 'points_end' IN ('first', 'total') THEN p_stage ->> 'points_end' END,
    'points_to', LEAST(GREATEST(COALESCE(public.qort_try_int(p_stage ->> 'points_to'), 0), 0), 99))
  END;
$$;

-- Vienos poros skaičių patikra: [16, 8].
CREATE OR REPLACE FUNCTION public.qort_rotation_score(p jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = public
AS $$
BEGIN
  IF jsonb_typeof(p) IS DISTINCT FROM 'array' OR jsonb_array_length(p) <> 2
     OR COALESCE(p ->> 0, '') !~ '^\d{1,2}$' OR COALESCE(p ->> 1, '') !~ '^\d{1,2}$' THEN
    RAISE EXCEPTION 'Taškai turi būti skaičiai nuo 0 iki 99';
  END IF;
  p := jsonb_build_array((p ->> 0)::integer, (p ->> 1)::integer);
  IF p = '[0, 0]'::jsonb THEN
    RAISE EXCEPTION 'Nesužaistą mačą palikite tuščią';
  END IF;
  RETURN p;
END;
$$;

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
  v_scoring jsonb;
  v_sets jsonb;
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
  v_scoring := public.qort_rotation_scoring(v_stage);
  FOR i IN 0 .. jsonb_array_length(m.games) - 1 LOOP
    v_score := p_scores -> i;
    v_sets := NULL;
    IF jsonb_typeof(v_score) = 'null' THEN
      v_score := NULL;
    ELSE
      IF v_scoring ->> 'scoring' = 'sets' THEN
        IF jsonb_typeof(v_score) IS DISTINCT FROM 'array' OR jsonb_array_length(v_score) = 0
           OR jsonb_typeof(v_score -> 0) IS DISTINCT FROM 'array' THEN
          RAISE EXCEPTION 'Šiame turnyre vedami setai. Atnaujinkite programėlę.';
        END IF;
        IF jsonb_array_length(v_score) > 2 * (v_scoring ->> 'sets_to_win')::integer - 1 THEN
          RAISE EXCEPTION 'Per daug setų';
        END IF;
        SELECT jsonb_agg(public.qort_rotation_score(x) ORDER BY n) INTO v_sets
        FROM jsonb_array_elements(v_score) WITH ORDINALITY e(x, n);
        SELECT jsonb_build_array(count(*) FILTER (WHERE (x ->> 0)::integer > (x ->> 1)::integer),
                                 count(*) FILTER (WHERE (x ->> 0)::integer < (x ->> 1)::integer))
        INTO v_score FROM jsonb_array_elements(v_sets) x;
      ELSE
        v_score := public.qort_rotation_score(v_score);
      END IF;
      v_played := v_played + 1;
    END IF;
    v_games := v_games || (((m.games -> i) - 'sets') || jsonb_build_object('s', v_score)
      || CASE WHEN v_sets IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('sets', v_sets) END);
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

-- Asmeninė lentelė. Finalo ketverto vietas lemia finalas, kitų — visi mačai.
-- Sužaidę mažiau, nei reikalauja organizatorius, stovi žemiau. Žaidžiant setais
-- points ir against — geimai (taškai) visuose setuose, average — laimėtų mačų
-- dalis. Lemiamas trumpas setas iki 10, kai kiti iki 6, skaičiuojamas kaip 1:0.
CREATE OR REPLACE FUNCTION public.qort_rotation_table(p_tournament_id uuid, p_stage text)
RETURNS TABLE (user_id uuid, games integer, wins integer, points integer, against integer,
               average numeric, enough boolean, place integer)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  WITH rules AS (
    SELECT public.qort_rotation_scoring(public.qort_match_stage(p_tournament_id, p_stage)) AS r
  ), rule AS (
    SELECT r ->> 'scoring' = 'sets' AS by_sets,
           (r ->> 'last_set_to')::integer > (r ->> 'set_to')::integer AS short_last,
           2 * (r ->> 'sets_to_win')::integer - 1 AS last_set
    FROM rules
  ), played AS (
    SELECT u.id::uuid AS uid, m.is_final, r.by_sets,
           (g -> 's' ->> x.own)::integer AS own, (g -> 's' ->> (1 - x.own))::integer AS other,
           t.own AS set_own, t.other AS set_other
    FROM rule r
    CROSS JOIN public.rotation_meetings m
    CROSS JOIN LATERAL jsonb_array_elements(m.games) g
    CROSS JOIN (VALUES ('a', 0), ('b', 1)) x(side, own)
    CROSS JOIN LATERAL jsonb_array_elements_text(g -> x.side) u(id)
    CROSS JOIN LATERAL (
      SELECT sum(CASE WHEN q.short THEN (q.a > q.b)::integer ELSE q.a END)::integer AS own,
             sum(CASE WHEN q.short THEN (q.b > q.a)::integer ELSE q.b END)::integer AS other
      FROM (SELECT (e ->> x.own)::integer AS a, (e ->> (1 - x.own))::integer AS b,
                   COALESCE(r.short_last AND n = r.last_set AND n > 1, false) AS short
            FROM jsonb_array_elements(CASE jsonb_typeof(g -> 'sets') WHEN 'array' THEN g -> 'sets'
                                      ELSE jsonb_build_array(g -> 's') END) WITH ORDINALITY z(e, n)) q
    ) t
    WHERE m.tournament_id = p_tournament_id AND m.stage = p_stage
      AND m.status = 'completed' AND jsonb_typeof(g -> 's') = 'array'
  ), k AS (
    SELECT uid, is_final, set_own, set_other, own > other AS won,
           CASE WHEN NOT by_sets THEN own WHEN own > other THEN 1 WHEN own = other THEN 0.5 ELSE 0 END::numeric AS k1,
           (own - other)::numeric AS k2,
           CASE WHEN by_sets THEN set_own - set_other ELSE (own > other)::integer END::numeric AS k3
    FROM played
  ), s AS (
    SELECT uid, count(*)::integer AS games, (count(*) FILTER (WHERE won))::integer AS wins,
           sum(set_own)::integer AS points, sum(set_other)::integer AS against,
           avg(k1) AS a1, avg(k2) AS a2, avg(k3) AS a3,
           count(*) >= public.qort_rotation_setting(
             public.qort_match_stage(p_tournament_id, p_stage), 'min_games') AS enough,
           avg(k1) FILTER (WHERE is_final) AS f1, avg(k2) FILTER (WHERE is_final) AS f2,
           avg(k3) FILTER (WHERE is_final) AS f3
    FROM k GROUP BY uid
  )
  SELECT s.uid, s.games, s.wins, s.points, s.against, round(s.a1, 2), s.enough,
         (rank() OVER (ORDER BY s.f1 IS NULL, s.f1 DESC, s.f2 DESC, s.f3 DESC, s.enough DESC,
                       s.a1 DESC, s.a2 DESC, s.a3 DESC))::integer
  FROM s;
$$;

CREATE OR REPLACE FUNCTION public.rotation_state(p_tournament_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'stage', s.stage,
    'round', s.round,
    'stage_mode', public.qort_match_stage(p_tournament_id, s.stage) ->> 'scheduling_type',
    'scoring', public.qort_rotation_scoring(public.qort_match_stage(p_tournament_id, s.stage)),
    'rounds', public.qort_rotation_setting(public.qort_match_stage(p_tournament_id, s.stage), 'rounds'),
    'min_games', public.qort_rotation_setting(public.qort_match_stage(p_tournament_id, s.stage), 'min_games'),
    'meetings', (SELECT jsonb_agg(public.qort_rotation_json(m)
        || CASE WHEN m.status = 'disputed' AND c.control
             THEN jsonb_build_object('dispute_reason', m.dispute_reason) ELSE '{}'::jsonb END
        ORDER BY m.round DESC, m.num)
      FROM public.rotation_meetings m WHERE m.tournament_id = p_tournament_id AND m.stage = s.stage),
    'table', (SELECT COALESCE(jsonb_agg(to_jsonb(t) || jsonb_build_object(
        'name', public.qort_match_side_name(p_tournament_id, t.user_id)) ORDER BY t.place), '[]'::jsonb)
      FROM public.qort_rotation_table(p_tournament_id, s.stage) t)) ORDER BY s.stage), '[]'::jsonb)
  FROM (SELECT stage, max(round) AS round FROM public.rotation_meetings
        WHERE tournament_id = p_tournament_id GROUP BY stage) s
  CROSS JOIN (SELECT COALESCE(public.qort_caller_manages_tournament(p_tournament_id), false)
                  OR COALESCE(public.qort_caller_helps_tournament(p_tournament_id), false) AS control) c;
$$;

CREATE OR REPLACE FUNCTION public.my_rotation_meetings()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT COALESCE(jsonb_agg(public.qort_rotation_json(m) || jsonb_build_object(
    'tournament_name', t.name,
    'scoring', public.qort_rotation_scoring(public.qort_match_stage(m.tournament_id, m.stage)),
    'stage_mode', public.qort_match_stage(m.tournament_id, m.stage) ->> 'scheduling_type')
    ORDER BY m.scheduled_time NULLS LAST, m.deadline), '[]'::jsonb)
  FROM public.rotation_players me
  JOIN public.rotation_meetings m ON m.id = me.meeting_id
  JOIN public.tournaments t ON t.id = m.tournament_id
  WHERE me.user_id = auth.uid() AND m.status IN ('open', 'waiting', 'disputed')
    AND NOT public.qort_tournament_is_closed(m.tournament_id);
$$;

REVOKE EXECUTE ON FUNCTION
  public.qort_rotation_scoring(jsonb),
  public.qort_rotation_score(jsonb)
FROM PUBLIC, anon, authenticated;

COMMIT;
