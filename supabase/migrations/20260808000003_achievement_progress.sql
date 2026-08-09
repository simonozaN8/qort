-- =============================================================================
-- get_user_achievements: realus progress_current / progress_needed + reward_xp
-- =============================================================================

DROP FUNCTION IF EXISTS public.get_user_achievements(UUID);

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
  progress_needed INTEGER,
  reward_xp INTEGER
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  a RECORD;
  v_criteria_type TEXT;
  v_needed INTEGER;
  v_current INTEGER;
  v_already_unlocked BOOLEAN;
  v_unlocked_at TIMESTAMPTZ;
  v_streak INTEGER;
  v_prev_win BOOLEAN;
  m RECORD;
BEGIN
  FOR a IN
    SELECT *
    FROM public.achievements ach
    WHERE ach.is_hidden = FALSE
       OR EXISTS (
         SELECT 1 FROM public.user_achievements ua
         WHERE ua.user_id = p_user_id AND ua.achievement_id = ach.id
       )
    ORDER BY ach.sort_order
  LOOP
    v_criteria_type := a.criteria->>'type';
    v_needed := COALESCE(
      (a.criteria->>'count')::int,
      (a.criteria->>'position')::int,
      (a.criteria->>'level')::int,
      1
    );
    v_current := 0;
    v_unlocked_at := NULL;

    SELECT TRUE, ua.unlocked_at
    INTO v_already_unlocked, v_unlocked_at
    FROM public.user_achievements ua
    WHERE ua.user_id = p_user_id AND ua.achievement_id = a.id;

    v_already_unlocked := COALESCE(v_already_unlocked, FALSE);

    IF v_criteria_type = 'welcome' THEN
      v_current := 1;
      v_needed := 1;

    ELSIF v_criteria_type = 'profile_complete' THEN
      SELECT
        (CASE WHEN p.photo_url IS NOT NULL AND TRIM(p.photo_url) <> '' THEN 1 ELSE 0 END) +
        (CASE WHEN p.city IS NOT NULL AND TRIM(p.city) <> '' THEN 1 ELSE 0 END) +
        (CASE WHEN (SELECT COUNT(*) FROM public.user_sports us WHERE us.user_id = p.id) >= 1
              THEN 1 ELSE 0 END)
      INTO v_current
      FROM public.profiles p
      WHERE p.id = p_user_id;
      v_needed := 3;

    ELSIF v_criteria_type = 'match_count' THEN
      SELECT COUNT(*)::int INTO v_current
      FROM public.matches
      WHERE status = 'completed'
        AND (player1_id = p_user_id OR player2_id = p_user_id
             OR COALESCE(match_details->'team1_players', '[]'::jsonb)
                  @> jsonb_build_array(p_user_id::text)
             OR COALESCE(match_details->'team2_players', '[]'::jsonb)
                  @> jsonb_build_array(p_user_id::text));

    ELSIF v_criteria_type = 'wins_count' THEN
      SELECT COUNT(*)::int INTO v_current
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

    ELSIF v_criteria_type = 'win_streak' THEN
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
      v_current := v_streak;

    ELSIF v_criteria_type = 'tournament_count' THEN
      SELECT COUNT(*)::int INTO v_current
      FROM public.tournament_participants
      WHERE user_id = p_user_id;

    ELSIF v_criteria_type = 'tournament_win' THEN
      SELECT COUNT(*)::int INTO v_current
      FROM public.tournament_participants
      WHERE user_id = p_user_id AND final_place = 1;
      v_needed := 1;

    ELSIF v_criteria_type = 'tournament_top' THEN
      SELECT COUNT(*)::int INTO v_current
      FROM public.tournament_participants
      WHERE user_id = p_user_id
        AND final_place IS NOT NULL
        AND final_place <= COALESCE((a.criteria->>'position')::int, 3);
      v_needed := 1;
      -- Progresui rodom 0/1 ar yra bent vienas top finish
      IF v_current > 0 THEN
        v_current := 1;
      END IF;

    ELSIF v_criteria_type = 'blitz_count' THEN
      SELECT COUNT(*)::int INTO v_current
      FROM public.blitz_participants
      WHERE user_id = p_user_id;

    ELSIF v_criteria_type = 'blitz_created' THEN
      SELECT COUNT(*)::int INTO v_current
      FROM public.blitz_lobbies
      WHERE host_id = p_user_id;

    ELSIF v_criteria_type = 'blitz_wins' THEN
      SELECT COUNT(*)::int INTO v_current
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

    ELSIF v_criteria_type = 'xp_total' THEN
      SELECT COALESCE(xp, 0) INTO v_current
      FROM public.profiles
      WHERE id = p_user_id;

    ELSIF v_criteria_type = 'different_sports' THEN
      SELECT COUNT(DISTINCT sport)::int INTO v_current
      FROM public.user_sports
      WHERE user_id = p_user_id;

    ELSIF v_criteria_type = 'all_modes' THEN
      SELECT
        (CASE WHEN EXISTS (
          SELECT 1 FROM public.tournament_participants WHERE user_id = p_user_id
        ) THEN 1 ELSE 0 END) +
        (CASE WHEN EXISTS (
          SELECT 1 FROM public.matches
          WHERE status = 'completed'
            AND (player1_id = p_user_id OR player2_id = p_user_id)
            AND tournament_id IS NULL
            AND COALESCE(match_details->>'match_type', '') <> 'blitz'
        ) THEN 1 ELSE 0 END) +
        (CASE WHEN EXISTS (
          SELECT 1 FROM public.blitz_participants WHERE user_id = p_user_id
        ) THEN 1 ELSE 0 END) +
        (CASE WHEN EXISTS (
          SELECT 1 FROM public.external_records WHERE user_id = p_user_id
        ) THEN 1 ELSE 0 END)
      INTO v_current;
      v_needed := 4;

    ELSIF v_criteria_type = 'level_reached' THEN
      SELECT COALESCE(MAX(level), 0)::int INTO v_current
      FROM public.user_sports
      WHERE user_id = p_user_id;
    END IF;

    id := a.id;
    name := a.name;
    description := a.description;
    icon := a.icon;
    category := a.category;
    tier := a.tier;
    unlocked := v_already_unlocked;
    unlocked_at := v_unlocked_at;
    progress_current := COALESCE(v_current, 0);
    progress_needed := GREATEST(COALESCE(v_needed, 1), 1);
    reward_xp := COALESCE(a.reward_xp, 0);
    RETURN NEXT;
  END LOOP;

  RETURN;
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_user_achievements(UUID) TO authenticated;
