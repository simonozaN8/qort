-- =============================================================================
-- Turnyrų botai: reuse Blitz is_test_bot + auto-play + finish helpers
-- Pastaba: 20260808000008 jau užimtas (registration RPC) — šis failas 00009.
-- =============================================================================

-- Helper: super admin?
CREATE OR REPLACE FUNCTION public.is_super_admin_check(p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    (SELECT is_super_admin FROM public.profiles WHERE id = p_user_id),
    FALSE
  );
$$;

-- Botui pridėti sportą (lygis + RP), jei trūksta
CREATE OR REPLACE FUNCTION public.add_bot_sport_if_missing(
  p_bot_id UUID,
  p_sport TEXT,
  p_level INTEGER DEFAULT 3
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_level INTEGER;
  v_rp INTEGER;
BEGIN
  IF p_bot_id IS NULL OR p_sport IS NULL OR TRIM(p_sport) = '' THEN
    RETURN;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = p_bot_id AND is_test_bot = TRUE
  ) THEN
    RETURN;
  END IF;

  v_level := GREATEST(1, LEAST(COALESCE(p_level, 3), 6));
  v_rp := CASE v_level
    WHEN 1 THEN 800
    WHEN 2 THEN 1000
    WHEN 3 THEN 1200
    WHEN 4 THEN 1500
    WHEN 5 THEN 1800
    ELSE 2000
  END;

  IF NOT EXISTS (
    SELECT 1 FROM public.user_sports
    WHERE user_id = p_bot_id AND sport = p_sport
  ) THEN
    INSERT INTO public.user_sports (
      user_id, sport, level, official_rp, global_score
    ) VALUES (
      p_bot_id, p_sport, v_level, v_rp, v_rp
    );
  END IF;
END;
$$;

-- Pridėti botus į turnyrą (apeina registracijos INSERT RLS)
CREATE OR REPLACE FUNCTION public.join_bots_to_tournament(
  p_tournament_id UUID,
  p_bot_count INTEGER DEFAULT 8,
  p_division TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id UUID;
  v_tournament RECORD;
  v_bot RECORD;
  v_joined_count INTEGER := 0;
  v_current_count INTEGER;
  v_max_participants INTEGER;
  v_can_join INTEGER;
  v_nick TEXT;
  v_level INTEGER;
BEGIN
  v_user_id := auth.uid();
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_authenticated');
  END IF;

  IF NOT public.is_super_admin_check(v_user_id) THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_super_admin');
  END IF;

  IF p_bot_count IS NULL OR p_bot_count < 1 OR p_bot_count > 64 THEN
    RETURN jsonb_build_object('success', false, 'error', 'invalid_count');
  END IF;

  SELECT * INTO v_tournament
  FROM public.tournaments
  WHERE id = p_tournament_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'tournament_not_found');
  END IF;

  SELECT COUNT(*)::INTEGER INTO v_current_count
  FROM public.tournament_participants
  WHERE tournament_id = p_tournament_id;

  v_max_participants := COALESCE(v_tournament.max_participants, 64);
  v_can_join := LEAST(p_bot_count, GREATEST(v_max_participants - v_current_count, 0));

  IF v_can_join <= 0 THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'tournament_full',
      'current', v_current_count,
      'max', v_max_participants
    );
  END IF;

  FOR v_bot IN
    SELECT p.id, p.nickname
    FROM public.profiles p
    WHERE p.is_test_bot = TRUE
      AND NOT EXISTS (
        SELECT 1 FROM public.tournament_participants tp
        WHERE tp.tournament_id = p_tournament_id AND tp.user_id = p.id
      )
    ORDER BY p.created_at NULLS LAST, p.nickname
    LIMIT v_can_join
  LOOP
    v_level := 2 + floor(random() * 3)::INT;
    PERFORM public.add_bot_sport_if_missing(
      v_bot.id,
      v_tournament.sport,
      v_level
    );

    v_nick := COALESCE(NULLIF(TRIM(v_bot.nickname), ''), 'Bot');

    INSERT INTO public.tournament_participants (
      tournament_id,
      user_id,
      team_name,
      division,
      payment_status,
      status
    ) VALUES (
      p_tournament_id,
      v_bot.id,
      v_nick,
      p_division,
      NULL,
      'active'
    )
    ON CONFLICT (tournament_id, user_id) DO NOTHING;
  END LOOP;

  SELECT COUNT(*)::INTEGER - v_current_count INTO v_joined_count
  FROM public.tournament_participants
  WHERE tournament_id = p_tournament_id;

  v_joined_count := GREATEST(COALESCE(v_joined_count, 0), 0);

  IF v_joined_count < v_can_join THEN
    RETURN jsonb_build_object(
      'success', true,
      'joined', v_joined_count,
      'requested', p_bot_count,
      'warning', 'insufficient_bots_in_pool',
      'suggestion', 'Call create_test_bots(N) first',
      'total_participants', v_current_count + v_joined_count
    );
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'joined', v_joined_count,
    'requested', p_bot_count,
    'total_participants', v_current_count + v_joined_count
  );
END;
$$;

-- Auto-play: užbaigti esamus 1v1 scheduled mačus (random). Bracket advance — Flutter.
CREATE OR REPLACE FUNCTION public.auto_play_tournament_matches(
  p_tournament_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id UUID;
  v_match RECORD;
  v_played_count INTEGER := 0;
  v_score_p1 INTEGER;
  v_score_p2 INTEGER;
  v_winner_id UUID;
  v_score_str TEXT;
  v_details JSONB;
BEGIN
  v_user_id := auth.uid();
  IF v_user_id IS NULL OR NOT public.is_super_admin_check(v_user_id) THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_super_admin');
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.tournaments WHERE id = p_tournament_id) THEN
    RETURN jsonb_build_object('success', false, 'error', 'tournament_not_found');
  END IF;

  FOR v_match IN
    SELECT *
    FROM public.matches
    WHERE tournament_id = p_tournament_id
      AND status IN ('scheduled', 'ready', 'ongoing', 'active')
      AND player1_id IS NOT NULL
      AND player2_id IS NOT NULL
      AND COALESCE(match_details->>'is_bye', 'false') <> 'true'
      AND COALESCE(match_details->>'score_str', '') <> 'BYE'
    ORDER BY COALESCE(round, 0), COALESCE(match_num, 0), created_at
  LOOP
    IF random() < 0.5 THEN
      v_winner_id := v_match.player1_id;
      v_score_p1 := 2;
      v_score_p2 := floor(random() * 2)::INT;
      IF v_score_p2 = 0 THEN
        v_score_str := format(
          '6-%s, 6-%s',
          floor(random() * 5)::INT,
          floor(random() * 5)::INT
        );
      ELSE
        v_score_str := format(
          '6-%s, %s-6, 6-%s',
          floor(random() * 5)::INT,
          floor(random() * 5)::INT,
          floor(random() * 5)::INT
        );
      END IF;
    ELSE
      v_winner_id := v_match.player2_id;
      v_score_p1 := floor(random() * 2)::INT;
      v_score_p2 := 2;
      IF v_score_p1 = 0 THEN
        v_score_str := format(
          '%s-6, %s-6',
          floor(random() * 5)::INT,
          floor(random() * 5)::INT
        );
      ELSE
        v_score_str := format(
          '6-%s, %s-6, %s-6',
          floor(random() * 5)::INT,
          floor(random() * 5)::INT,
          floor(random() * 5)::INT
        );
      END IF;
    END IF;

    v_details := COALESCE(v_match.match_details, '{}'::jsonb) || jsonb_build_object(
      'score_str', v_score_str,
      'auto_played', true
    );

    UPDATE public.matches SET
      winner_id = v_winner_id,
      score_p1 = v_score_p1,
      score_p2 = v_score_p2,
      status = 'completed',
      completed_at = NOW(),
      match_details = v_details
    WHERE id = v_match.id;

    v_played_count := v_played_count + 1;
  END LOOP;

  RETURN jsonb_build_object(
    'success', true,
    'played', v_played_count
  );
END;
$$;

-- Finish: final_place 1–3 + status finished (RP/XP geriau per TournamentEngine UI)
ALTER TABLE public.tournaments
  ADD COLUMN IF NOT EXISTS finished_at TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION public.finish_tournament_with_awards(
  p_tournament_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id UUID;
  v_tournament RECORD;
  v_winner_id UUID;
  v_second_id UUID;
  v_third_id UUID;
  v_final_match RECORD;
  v_max_round INTEGER;
BEGIN
  v_user_id := auth.uid();
  IF v_user_id IS NULL OR NOT public.is_super_admin_check(v_user_id) THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_super_admin');
  END IF;

  SELECT * INTO v_tournament
  FROM public.tournaments
  WHERE id = p_tournament_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'tournament_not_found');
  END IF;

  SELECT COALESCE(MAX(round), 0) INTO v_max_round
  FROM public.matches
  WHERE tournament_id = p_tournament_id
    AND status = 'completed'
    AND COALESCE(round, 0) > 0
    AND COALESCE(round, 0) < 90;

  SELECT * INTO v_final_match
  FROM public.matches
  WHERE tournament_id = p_tournament_id
    AND status = 'completed'
    AND winner_id IS NOT NULL
    AND COALESCE(round, 0) = v_max_round
  ORDER BY match_num NULLS LAST, created_at DESC
  LIMIT 1;

  IF FOUND THEN
    v_winner_id := v_final_match.winner_id;
    v_second_id := CASE
      WHEN v_final_match.winner_id = v_final_match.player1_id
        THEN v_final_match.player2_id
      ELSE v_final_match.player1_id
    END;

    -- 3 vieta: round 99 (jei yra) arba pusfinalio pralaimėtojas
    SELECT winner_id INTO v_third_id
    FROM public.matches
    WHERE tournament_id = p_tournament_id
      AND status = 'completed'
      AND round = 99
    LIMIT 1;

    IF v_third_id IS NULL AND v_max_round > 1 THEN
      SELECT CASE
        WHEN winner_id = player1_id THEN player2_id
        ELSE player1_id
      END INTO v_third_id
      FROM public.matches
      WHERE tournament_id = p_tournament_id
        AND status = 'completed'
        AND round = v_max_round - 1
        AND winner_id IS DISTINCT FROM v_winner_id
      ORDER BY created_at DESC
      LIMIT 1;
    END IF;

    IF v_winner_id IS NOT NULL THEN
      UPDATE public.tournament_participants
      SET final_place = 1
      WHERE tournament_id = p_tournament_id AND user_id = v_winner_id;
    END IF;

    IF v_second_id IS NOT NULL THEN
      UPDATE public.tournament_participants
      SET final_place = 2
      WHERE tournament_id = p_tournament_id AND user_id = v_second_id;
    END IF;

    IF v_third_id IS NOT NULL THEN
      UPDATE public.tournament_participants
      SET final_place = 3
      WHERE tournament_id = p_tournament_id AND user_id = v_third_id;
    END IF;

    -- Medalio trigger ant final_place; achievements
    BEGIN
      IF v_winner_id IS NOT NULL THEN
        PERFORM * FROM public.check_user_achievements(v_winner_id);
      END IF;
      IF v_second_id IS NOT NULL THEN
        PERFORM * FROM public.check_user_achievements(v_second_id);
      END IF;
      IF v_third_id IS NOT NULL THEN
        PERFORM * FROM public.check_user_achievements(v_third_id);
      END IF;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'finish_tournament achievements: %', SQLERRM;
    END;
  END IF;

  UPDATE public.tournaments
  SET status = 'finished',
      finished_at = NOW()
  WHERE id = p_tournament_id;

  RETURN jsonb_build_object(
    'success', true,
    'winner_id', v_winner_id,
    'second_id', v_second_id,
    'third_id', v_third_id,
    'status', 'finished'
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.is_super_admin_check(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.add_bot_sport_if_missing(UUID, TEXT, INTEGER)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.join_bots_to_tournament(UUID, INTEGER, TEXT)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.auto_play_tournament_matches(UUID)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.finish_tournament_with_awards(UUID)
  TO authenticated;
