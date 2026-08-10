-- =============================================================================
-- Dinaminis turnyro RP pool + juostų paskirstymas
-- rp_value = 0 / NULL → pool = dalyvių sk. × 10
-- RP į user_sports per award_user_sport_rp (ne award_points — ten tik xp/bp)
-- =============================================================================

CREATE OR REPLACE FUNCTION public.distribute_tournament_rp(
  p_tournament_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tournament RECORD;
  v_participant RECORD;
  v_participant_count INTEGER;
  v_pool INTEGER;
  v_place INTEGER;
  v_rp INTEGER;
  v_percent NUMERIC;
  v_distributed INTEGER := 0;
  v_sport TEXT;
BEGIN
  SELECT * INTO v_tournament
  FROM public.tournaments
  WHERE id = p_tournament_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_found');
  END IF;

  IF v_tournament.status IN ('finished', 'completed') THEN
    RETURN jsonb_build_object('success', false, 'error', 'already_finished');
  END IF;

  SELECT COUNT(*)::int INTO v_participant_count
  FROM public.tournament_participants
  WHERE tournament_id = p_tournament_id;

  IF v_participant_count = 0 THEN
    RETURN jsonb_build_object('success', false, 'error', 'no_participants');
  END IF;

  v_pool := COALESCE(NULLIF(v_tournament.rp_value, 0), v_participant_count * 10);
  v_sport := COALESCE(v_tournament.sport, 'Tenisas');

  FOR v_participant IN
    SELECT *
    FROM public.tournament_participants
    WHERE tournament_id = p_tournament_id
    ORDER BY COALESCE(final_place, 99999), id
  LOOP
    v_place := COALESCE(v_participant.final_place, v_participant_count);

    v_percent := CASE
      WHEN v_place = 1 THEN 0.25
      WHEN v_place = 2 THEN 0.15
      WHEN v_place <= 4 THEN 0.08
      WHEN v_place <= 8 THEN 0.04
      WHEN v_place <= 16 THEN 0.02
      WHEN v_place <= 32 THEN 0.01
      WHEN v_place <= 64 THEN 0.005
      WHEN v_place <= 128 THEN 0.0025
      ELSE 0.001
    END;

    v_rp := GREATEST(1, ROUND(v_pool * v_percent)::int);

    UPDATE public.tournament_participants
    SET earned_rp = v_rp,
        final_place = COALESCE(final_place, v_place)
    WHERE id = v_participant.id;

    PERFORM public.award_user_sport_rp(
      v_participant.user_id,
      v_sport,
      v_rp,
      COALESCE(v_tournament.name, 'Turnyras')
        || ' (' || v_place || ' vieta)'
    );

    v_distributed := v_distributed + 1;
  END LOOP;

  UPDATE public.tournaments
  SET status = 'finished',
      finished_at = COALESCE(finished_at, NOW())
  WHERE id = p_tournament_id;

  RETURN jsonb_build_object(
    'success', true,
    'distributed', v_distributed,
    'pool', v_pool,
    'participant_count', v_participant_count
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.distribute_tournament_rp(UUID) TO authenticated;

COMMENT ON FUNCTION public.distribute_tournament_rp(UUID) IS
  'Paskirsto turnyro RP pagal juostas (final_place). rp_value=0 → dinaminis pool.';
