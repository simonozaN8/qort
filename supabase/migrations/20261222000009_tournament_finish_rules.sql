-- =============================================================================
-- Turnyro užbaigimas su nesužaistais mačais ir turnyro atšaukimas.
--
-- Mėgėjų turnyruose dalis mačų lieka nesužaista, o kai kas nesužaidžia nei
-- vieno. Todėl užbaigti galima visada, bet:
--   * nesužaisti mačai pažymimi „neįvyko“ (cancelled + outcome = not_played);
--   * nė karto nežaidęs dalyvis negauna nei vietos, nei RP, ir RP fondas
--     skaičiuojamas tik pagal žaidusius;
--   * vienodą vietą užėmę dalyviai pasidalija tų vietų RP po lygiai;
--   * vietos skaičiuojamos kiekvienoje grupėje (divizione) atskirai.
-- Nesusirinkus dalyviams valdytojas turnyrą atšaukia: cancel_tournament().
--
-- „Taškai jau išdalinti“ dabar reiškia finished_at, o ne status = 'finished':
-- update_event_lifecycle() pasibaigus datai pats nustato 'finished', ir
-- organizatorius nebegalėdavo išdalinti taškų.
-- =============================================================================

CREATE OR REPLACE FUNCTION public.finalize_tournament_results(
  p_tournament_id uuid,
  p_results jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_t record;
  v_custom_pool integer := 0;
  v_row record;
  v_awarded integer := 0;
  v_pool integer := 0;
  v_count integer;
  v_unplayed integer;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_t FROM public.tournaments WHERE id = p_tournament_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_found');
  END IF;
  IF NOT public.qort_caller_manages_tournament(p_tournament_id) THEN
    RAISE EXCEPTION 'only tournament managers can finalize' USING ERRCODE = '42501';
  END IF;
  IF v_t.finished_at IS NOT NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'already_finished');
  END IF;
  IF v_t.status = 'cancelled' THEN
    RETURN jsonb_build_object('success', false, 'error', 'cancelled');
  END IF;
  IF jsonb_typeof(p_results) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'p_results must be a JSON array';
  END IF;

  SELECT COUNT(*)::int INTO v_count
  FROM public.tournament_participants WHERE tournament_id = p_tournament_id;
  IF v_count = 0 THEN
    RETURN jsonb_build_object('success', false, 'error', 'no_participants');
  END IF;

  -- Individualus RP fondas — tik patvirtintam renginiui arba admino turnyrui.
  IF COALESCE(v_t.rp_value, 0) > 0 AND (
      EXISTS (SELECT 1 FROM public.events e
              WHERE e.id = v_t.event_id AND e.approval_status = 'approved')
      OR EXISTS (SELECT 1 FROM public.profiles p
                 WHERE p.id = v_t.owner_id
                   AND (p.is_super_admin = true OR p.is_admin = true
                        OR lower(coalesce(p.role, '')) IN ('admin', 'superadmin')))
  ) THEN
    v_custom_pool := v_t.rp_value;
  END IF;

  FOR v_row IN
    WITH played AS (
      -- Žaidė = dalyvavo įvykusiame mače. BYE ir neatvykusiojo techninis
      -- pralaimėjimas (walkover) žaidimu nelaikomi.
      SELECT DISTINCT u.uid
      FROM public.matches m
      CROSS JOIN LATERAL (VALUES (m.player1_id), (m.player2_id)) u(uid)
      WHERE m.tournament_id = p_tournament_id
        AND m.status = 'completed'
        AND m.player1_id IS NOT NULL AND m.player2_id IS NOT NULL
        AND COALESCE(m.match_details->>'score_str', '') <> 'BYE'
        AND NOT (COALESCE(m.match_details->>'walkover', '') = 'true'
                 AND u.uid IS DISTINCT FROM m.winner_id)
    ),
    input AS (
      SELECT DISTINCT ON (r->>'participant_id')
             r->>'participant_id' AS pid,
             (r->>'final_place')::int AS place,
             COALESCE(r->>'group', '') AS grp,
             LEAST(GREATEST(COALESCE((r->>'earned_xp')::int, 0), 0), 10000) AS xp
      FROM jsonb_array_elements(p_results) r
      ORDER BY r->>'participant_id'
    ),
    ranked AS (
      SELECT tp.id, tp.user_id, COALESCE(i.xp, 0) AS xp,
             COALESCE(i.grp, '') AS grp,
             rank() OVER g AS place,
             COUNT(*) OVER (PARTITION BY COALESCE(i.grp, ''),
                            COALESCE(i.place, 1000000)) AS tied,
             COUNT(*) OVER (PARTITION BY COALESCE(i.grp, '')) AS grp_size,
             COUNT(*) OVER () AS total
      FROM public.tournament_participants tp
      JOIN played p ON p.uid = tp.user_id
      LEFT JOIN input i ON i.pid = tp.id::text
      WHERE tp.tournament_id = p_tournament_id
      WINDOW g AS (PARTITION BY COALESCE(i.grp, '')
                   ORDER BY COALESCE(i.place, 1000000))
    ),
    pooled AS (
      SELECT r.*,
             CASE WHEN v_custom_pool > 0
                  THEN ROUND(v_custom_pool * r.grp_size::numeric / r.total)::int
                  ELSE GREATEST(r.grp_size, 2)::int * 10 END AS pool
      FROM ranked r
    )
    SELECT p.*,
           (SELECT ROUND(AVG(public.qort_rp_for_place(s::int, p.pool)))::int
            FROM generate_series(p.place, p.place + p.tied - 1) s) AS rp
    FROM pooled p
  LOOP
    UPDATE public.tournament_participants
    SET final_place = v_row.place, earned_rp = v_row.rp, earned_xp = v_row.xp
    WHERE id = v_row.id;

    PERFORM public.award_user_sport_rp(
      v_row.user_id, COALESCE(v_t.sport, 'Tenisas'), v_row.rp,
      COALESCE(v_t.name, 'Turnyras'));
    v_awarded := v_awarded + 1;
  END LOOP;

  IF v_awarded = 0 THEN
    RETURN jsonb_build_object('success', false, 'error', 'nothing_played');
  END IF;

  UPDATE public.tournament_participants tp
  SET final_place = NULL, earned_rp = 0, earned_xp = 0
  WHERE tp.tournament_id = p_tournament_id
    AND NOT EXISTS (
      SELECT 1 FROM public.matches m
      WHERE m.tournament_id = p_tournament_id AND m.status = 'completed'
        AND m.player1_id IS NOT NULL AND m.player2_id IS NOT NULL
        AND COALESCE(m.match_details->>'score_str', '') <> 'BYE'
        AND (m.winner_id = tp.user_id
             OR (tp.user_id IN (m.player1_id, m.player2_id)
                 AND COALESCE(m.match_details->>'walkover', '') <> 'true')));

  UPDATE public.matches
  SET status = 'cancelled',
      match_details = COALESCE(match_details, '{}'::jsonb)
                      || jsonb_build_object('outcome', 'not_played')
  WHERE tournament_id = p_tournament_id
    AND status IS DISTINCT FROM 'completed'
    AND status IS DISTINCT FROM 'cancelled';
  GET DIAGNOSTICS v_unplayed = ROW_COUNT;

  UPDATE public.tournaments
  SET status = 'finished', finished_at = NOW()
  WHERE id = p_tournament_id;

  SELECT COALESCE(SUM(earned_rp), 0)::int INTO v_pool
  FROM public.tournament_participants WHERE tournament_id = p_tournament_id;

  RETURN jsonb_build_object(
    'success', true,
    'rp_total', v_pool,
    'awarded', v_awarded,
    'participant_count', v_count,
    'unplayed_matches', v_unplayed
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.finalize_tournament_results(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finalize_tournament_results(uuid, jsonb) TO authenticated;

-- Atšaukimas: niekam nei vietų, nei RP; dalyviams — pranešimas. ---------------
CREATE OR REPLACE FUNCTION public.cancel_tournament(
  p_tournament_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_t record;
  v_reason text := NULLIF(left(btrim(p_reason), 500), '');
  v_notified integer;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_t FROM public.tournaments WHERE id = p_tournament_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_found');
  END IF;
  IF NOT public.qort_caller_manages_tournament(p_tournament_id) THEN
    RAISE EXCEPTION 'only tournament managers can cancel' USING ERRCODE = '42501';
  END IF;
  IF v_t.finished_at IS NOT NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'already_finished');
  END IF;
  IF v_t.status = 'cancelled' THEN
    RETURN jsonb_build_object('success', false, 'error', 'cancelled');
  END IF;

  UPDATE public.tournaments SET status = 'cancelled' WHERE id = p_tournament_id;

  UPDATE public.tournament_participants
  SET final_place = NULL, earned_rp = 0, earned_xp = 0
  WHERE tournament_id = p_tournament_id;

  UPDATE public.matches
  SET status = 'cancelled',
      match_details = COALESCE(match_details, '{}'::jsonb)
                      || jsonb_build_object('outcome', 'not_played')
  WHERE tournament_id = p_tournament_id
    AND status IS DISTINCT FROM 'completed'
    AND status IS DISTINCT FROM 'cancelled';

  -- Renginys atšaukiamas, kai nebeliko nė vieno neatšaukto jo turnyro.
  UPDATE public.events e SET status = 'cancelled'
  WHERE e.id = v_t.event_id
    AND NOT EXISTS (SELECT 1 FROM public.tournaments t
                    WHERE t.event_id = e.id AND t.status IS DISTINCT FROM 'cancelled');

  INSERT INTO public.user_notifications (user_id, type, title, body, payload)
  SELECT DISTINCT tp.user_id, 'tournament_cancelled', 'Turnyras atšauktas',
         format('Turnyras „%s“ atšauktas.', COALESCE(v_t.name, 'Turnyras'))
           || COALESCE(' Priežastis: ' || v_reason, ''),
         jsonb_build_object('tournament_id', p_tournament_id)
  FROM public.tournament_participants tp
  JOIN auth.users u ON u.id = tp.user_id
  WHERE tp.tournament_id = p_tournament_id AND tp.user_id <> auth.uid();
  GET DIAGNOSTICS v_notified = ROW_COUNT;

  RETURN jsonb_build_object('success', true, 'notified', v_notified);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.cancel_tournament(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_tournament(uuid, text) TO authenticated;

-- Užbaigto (finished_at) ar atšaukto turnyro organizatorius neatidaro iš naujo:
-- kitaip tuos pačius RP būtų galima išdalinti kelis kartus.
CREATE OR REPLACE FUNCTION public.qort_guard_tournament()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NOT public.qort_is_client_call() OR public.qort_caller_is_admin() THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.rp_value := 0;
    NEW.finished_at := NULL;
  ELSE
    IF NEW.status IS DISTINCT FROM OLD.status
       AND NEW.status IS DISTINCT FROM 'archived'
       AND (OLD.finished_at IS NOT NULL OR OLD.status = 'cancelled') THEN
      RAISE EXCEPTION 'Užbaigto ar atšaukto turnyro atidaryti iš naujo negalima'
        USING ERRCODE = '42501';
    END IF;
    NEW.rp_value := OLD.rp_value;
    NEW.owner_id := OLD.owner_id;
    NEW.event_id := OLD.event_id;
    NEW.finished_at := OLD.finished_at;
  END IF;
  RETURN NEW;
END;
$$;
