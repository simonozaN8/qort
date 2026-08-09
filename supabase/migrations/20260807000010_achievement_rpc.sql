-- =============================================================================
-- check_user_achievements + get_user_achievements
-- =============================================================================

CREATE OR REPLACE FUNCTION public.check_user_achievements(p_user_id UUID)
RETURNS TABLE(
  achievement_id TEXT,
  was_unlocked BOOLEAN
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  a RECORD;
  v_criteria_type TEXT;
  v_count_needed INTEGER;
  v_actual_count INTEGER;
  v_meets_criteria BOOLEAN;
  v_already_has BOOLEAN;
  v_streak INTEGER;
  v_prev_win BOOLEAN;
  m RECORD;
BEGIN
  FOR a IN SELECT * FROM public.achievements ORDER BY sort_order LOOP
    v_criteria_type := a.criteria->>'type';
    v_meets_criteria := FALSE;

    SELECT EXISTS(
      SELECT 1 FROM public.user_achievements ua
      WHERE ua.user_id = p_user_id AND ua.achievement_id = a.id
    ) INTO v_already_has;

    IF v_already_has THEN
      CONTINUE;
    END IF;

    IF v_criteria_type = 'welcome' THEN
      v_meets_criteria := TRUE;

    ELSIF v_criteria_type = 'profile_complete' THEN
      SELECT EXISTS(
        SELECT 1 FROM public.profiles p
        WHERE p.id = p_user_id
          AND p.photo_url IS NOT NULL AND TRIM(p.photo_url) <> ''
          AND p.city IS NOT NULL AND TRIM(p.city) <> ''
          AND (SELECT COUNT(*) FROM public.user_sports us WHERE us.user_id = p.id) >= 1
      ) INTO v_meets_criteria;

    ELSIF v_criteria_type = 'match_count' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(*) INTO v_actual_count
      FROM public.matches
      WHERE status = 'completed'
        AND (player1_id = p_user_id OR player2_id = p_user_id
             OR COALESCE(match_details->'team1_players', '[]'::jsonb)
                  @> jsonb_build_array(p_user_id::text)
             OR COALESCE(match_details->'team2_players', '[]'::jsonb)
                  @> jsonb_build_array(p_user_id::text));
      v_meets_criteria := v_actual_count >= v_count_needed;

    ELSIF v_criteria_type = 'wins_count' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(*) INTO v_actual_count
      FROM public.matches m
      WHERE m.status = 'completed'
        AND (
          m.winner_id = p_user_id
          OR (
            m.match_details->>'winner_team_id' IS NOT NULL
            AND (
              (COALESCE(m.match_details->'team1_players', '[]'::jsonb)
                   @> jsonb_build_array(p_user_id::text)
                AND m.match_details->>'winner_team_id' = m.match_details->>'team1_id')
              OR
              (COALESCE(m.match_details->'team2_players', '[]'::jsonb)
                   @> jsonb_build_array(p_user_id::text)
                AND m.match_details->>'winner_team_id' = m.match_details->>'team2_id')
            )
          )
        );
      v_meets_criteria := v_actual_count >= v_count_needed;

    ELSIF v_criteria_type = 'win_streak' THEN
      v_count_needed := (a.criteria->>'count')::int;
      v_streak := 0;
      FOR m IN
        SELECT winner_id, match_details, completed_at
        FROM public.matches
        WHERE status = 'completed'
          AND (player1_id = p_user_id OR player2_id = p_user_id
               OR COALESCE(match_details->'team1_players', '[]'::jsonb)
                    @> jsonb_build_array(p_user_id::text)
               OR COALESCE(match_details->'team2_players', '[]'::jsonb)
                    @> jsonb_build_array(p_user_id::text))
          AND COALESCE((match_details->>'is_bye')::boolean, false) IS NOT TRUE
        ORDER BY completed_at DESC NULLS LAST
        LIMIT 30
      LOOP
        v_prev_win := (
          m.winner_id = p_user_id
          OR (
            m.match_details->>'winner_team_id' IS NOT NULL
            AND (
              (COALESCE(m.match_details->'team1_players', '[]'::jsonb)
                   @> jsonb_build_array(p_user_id::text)
                AND m.match_details->>'winner_team_id' = m.match_details->>'team1_id')
              OR
              (COALESCE(m.match_details->'team2_players', '[]'::jsonb)
                   @> jsonb_build_array(p_user_id::text)
                AND m.match_details->>'winner_team_id' = m.match_details->>'team2_id')
            )
          )
        );
        IF v_prev_win THEN
          v_streak := v_streak + 1;
        ELSE
          EXIT;
        END IF;
      END LOOP;
      v_meets_criteria := v_streak >= v_count_needed;

    ELSIF v_criteria_type = 'tournament_count' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(*) INTO v_actual_count
      FROM public.tournament_participants
      WHERE user_id = p_user_id;
      v_meets_criteria := v_actual_count >= v_count_needed;

    ELSIF v_criteria_type = 'tournament_win' THEN
      SELECT EXISTS(
        SELECT 1 FROM public.tournament_participants
        WHERE user_id = p_user_id AND final_place = 1
      ) INTO v_meets_criteria;

    ELSIF v_criteria_type = 'tournament_top' THEN
      v_count_needed := COALESCE((a.criteria->>'position')::int, 3);
      SELECT EXISTS(
        SELECT 1 FROM public.tournament_participants
        WHERE user_id = p_user_id
          AND final_place IS NOT NULL
          AND final_place <= v_count_needed
      ) INTO v_meets_criteria;

    ELSIF v_criteria_type = 'blitz_count' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(*) INTO v_actual_count
      FROM public.blitz_participants
      WHERE user_id = p_user_id;
      v_meets_criteria := v_actual_count >= v_count_needed;

    ELSIF v_criteria_type = 'blitz_created' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(*) INTO v_actual_count
      FROM public.blitz_lobbies
      WHERE host_id = p_user_id;
      v_meets_criteria := v_actual_count >= v_count_needed;

    ELSIF v_criteria_type = 'blitz_wins' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(*) INTO v_actual_count
      FROM public.matches m
      WHERE m.status = 'completed'
        AND (m.match_details->>'match_type') = 'blitz'
        AND (
          m.winner_id = p_user_id
          OR (
            m.match_details->>'winner_team_id' IS NOT NULL
            AND (
              (COALESCE(m.match_details->'team1_players', '[]'::jsonb)
                   @> jsonb_build_array(p_user_id::text)
                AND m.match_details->>'winner_team_id' = m.match_details->>'team1_id')
              OR
              (COALESCE(m.match_details->'team2_players', '[]'::jsonb)
                   @> jsonb_build_array(p_user_id::text)
                AND m.match_details->>'winner_team_id' = m.match_details->>'team2_id')
            )
          )
        );
      v_meets_criteria := v_actual_count >= v_count_needed;

    ELSIF v_criteria_type = 'xp_total' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COALESCE(xp, 0) INTO v_actual_count FROM public.profiles WHERE id = p_user_id;
      v_meets_criteria := v_actual_count >= v_count_needed;

    ELSIF v_criteria_type = 'level_reached' THEN
      v_count_needed := (a.criteria->>'level')::int;
      SELECT EXISTS(
        SELECT 1 FROM public.user_sports
        WHERE user_id = p_user_id AND level >= v_count_needed
      ) INTO v_meets_criteria;

    ELSIF v_criteria_type = 'different_sports' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(DISTINCT sport) INTO v_actual_count
      FROM public.user_sports WHERE user_id = p_user_id;
      v_meets_criteria := v_actual_count >= v_count_needed;

    ELSIF v_criteria_type = 'all_modes' THEN
      SELECT (
        EXISTS (
          SELECT 1 FROM public.tournament_participants WHERE user_id = p_user_id
        )
        AND EXISTS (
          SELECT 1 FROM public.matches
          WHERE status = 'completed'
            AND (player1_id = p_user_id OR player2_id = p_user_id)
            AND tournament_id IS NULL
            AND COALESCE(match_details->>'match_type', '') <> 'blitz'
        )
        AND EXISTS (
          SELECT 1 FROM public.blitz_participants WHERE user_id = p_user_id
        )
        AND EXISTS (
          SELECT 1 FROM public.external_records WHERE user_id = p_user_id
        )
      ) INTO v_meets_criteria;
    END IF;

    IF v_meets_criteria THEN
      INSERT INTO public.user_achievements (user_id, achievement_id)
      VALUES (p_user_id, a.id)
      ON CONFLICT (user_id, achievement_id) DO NOTHING;

      IF a.reward_xp > 0 THEN
        PERFORM public.award_points(
          p_user_id, 'xp', a.reward_xp,
          'achievement_' || a.id,
          'Pasiekimas: ' || a.name,
          NULL, 'achievement',
          jsonb_build_object('achievement_id', a.id)
        );
      END IF;

      IF COALESCE(a.reward_bp, 0) > 0 THEN
        PERFORM public.award_points(
          p_user_id, 'bp', a.reward_bp,
          'achievement_' || a.id,
          'Pasiekimas: ' || a.name,
          NULL, 'achievement',
          jsonb_build_object('achievement_id', a.id)
        );
      END IF;

      achievement_id := a.id;
      was_unlocked := TRUE;
      RETURN NEXT;
    END IF;
  END LOOP;

  RETURN;
END;
$$;

GRANT EXECUTE ON FUNCTION public.check_user_achievements(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_user_achievements(p_user_id UUID)
RETURNS TABLE(
  id TEXT,
  name TEXT,
  description TEXT,
  icon TEXT,
  category TEXT,
  tier TEXT,
  unlocked BOOLEAN,
  unlocked_at TIMESTAMPTZ,
  progress_current INTEGER,
  progress_needed INTEGER
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN QUERY
  SELECT
    a.id,
    a.name,
    a.description,
    a.icon,
    a.category,
    a.tier,
    (ua.id IS NOT NULL) AS unlocked,
    ua.unlocked_at,
    0::int AS progress_current,
    COALESCE((a.criteria->>'count')::int, (a.criteria->>'level')::int, 1) AS progress_needed
  FROM public.achievements a
  LEFT JOIN public.user_achievements ua
    ON ua.achievement_id = a.id AND ua.user_id = p_user_id
  WHERE a.is_hidden = FALSE OR ua.id IS NOT NULL
  ORDER BY a.sort_order;
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_user_achievements(UUID) TO authenticated;
