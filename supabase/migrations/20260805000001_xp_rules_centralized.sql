-- =============================================================================
-- QORT: Centralizuota xp_rules + award_xp_by_action + distribute_match_xp
-- Paleiskite SQL Editor → Run
-- =============================================================================

-- 1. Lentelė (jei dar nėra)
CREATE TABLE IF NOT EXISTS public.xp_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  action_code text NOT NULL UNIQUE,
  xp_amount integer NOT NULL DEFAULT 0,
  description text,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- 2. profiles.total_xp (kumuliatyvus XP)
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS total_xp integer DEFAULT 0;

UPDATE public.profiles
SET total_xp = COALESCE(xp, 0)
WHERE total_xp IS NULL OR total_xp = 0;

-- 3. Išvalyti seną xp_rules ir įrašyti strategiją
DELETE FROM public.xp_rules;

INSERT INTO public.xp_rules (action_code, xp_amount, description) VALUES
  ('welcome_bonus', 1000, 'Naujas vartotojas registruojasi'),
  ('training_match_won', 25, 'Treniruotės mačo laimėjimas'),
  ('training_match_lost', 10, 'Treniruotės mačo pralaimėjimas'),
  ('training_match_no_score', 10, 'Treniruotės mačas be rezultato'),
  ('open_match_created', 25, 'Atviras mačas - skelbimo kūrimas'),
  ('open_match_joined', 15, 'Atviras mačas - prisijungimas'),
  ('tournament_registered', 25, 'Turnyro registracija'),
  ('tournament_match_won', 25, 'Turnyro mačo laimėjimas'),
  ('tournament_match_lost', 10, 'Turnyro mačo pralaimėjimas'),
  ('blitz_lobby_created', 15, 'Blitz lobby sukūrimas'),
  ('blitz_lobby_joined', 10, 'Blitz - prisijungimas prie lobby'),
  ('blitz_match_won', 25, 'Blitz mačo laimėjimas'),
  ('blitz_match_lost', 10, 'Blitz mačo pralaimėjimas'),
  ('external_result_added', 5, 'Išorinis rezultatas pridėtas');

-- 4. RPC — award XP pagal action_code
CREATE OR REPLACE FUNCTION public.award_xp_by_action(
  p_user_id uuid,
  p_action_code text
) RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_amount integer;
BEGIN
  IF p_user_id IS NULL OR p_action_code IS NULL THEN
    RETURN 0;
  END IF;

  SELECT xp_amount INTO v_amount
  FROM public.xp_rules
  WHERE action_code = p_action_code
  LIMIT 1;

  IF v_amount IS NULL OR v_amount = 0 THEN
    RETURN 0;
  END IF;

  UPDATE public.profiles
  SET
    xp = COALESCE(xp, 0) + v_amount,
    total_xp = COALESCE(total_xp, 0) + v_amount
  WHERE id = p_user_id;

  RETURN v_amount;
END;
$$;

GRANT EXECUTE ON FUNCTION public.award_xp_by_action(uuid, text) TO authenticated;

-- 5. RLS
ALTER TABLE public.xp_rules ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "anyone_read_xp_rules" ON public.xp_rules;
CREATE POLICY "anyone_read_xp_rules" ON public.xp_rules
  FOR SELECT TO authenticated USING (true);

DROP POLICY IF EXISTS "super_admin_manage_xp_rules" ON public.xp_rules;
CREATE POLICY "super_admin_manage_xp_rules" ON public.xp_rules
  FOR ALL TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND is_super_admin = true
  ))
  WITH CHECK (EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND is_super_admin = true
  ));

-- 6. distribute_match_xp — naudoja xp_rules per match tipą
CREATE OR REPLACE FUNCTION public.distribute_match_xp(p_match_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  m matches%ROWTYPE;
  v_is_no_score boolean;
  v_is_blitz boolean;
  v_is_tournament boolean;
  v_won_code text;
  v_lost_code text;
  v_no_score_code text;
BEGIN
  SELECT * INTO m FROM matches WHERE id = p_match_id;
  IF NOT FOUND OR m.player1_id IS NULL OR m.player2_id IS NULL THEN
    RETURN;
  END IF;

  v_is_no_score := COALESCE((m.match_details->>'is_no_score')::boolean, false);
  v_is_blitz := COALESCE((m.match_details->>'match_type') = 'blitz', false);
  v_is_tournament := m.tournament_id IS NOT NULL;

  IF v_is_blitz THEN
    v_won_code := 'blitz_match_won';
    v_lost_code := 'blitz_match_lost';
    v_no_score_code := 'training_match_no_score';
  ELSIF v_is_tournament THEN
    v_won_code := 'tournament_match_won';
    v_lost_code := 'tournament_match_lost';
    v_no_score_code := 'training_match_no_score';  ELSE
    v_won_code := 'training_match_won';
    v_lost_code := 'training_match_lost';
    v_no_score_code := 'training_match_no_score';
  END IF;

  IF v_is_no_score THEN
    PERFORM public.award_xp_by_action(m.player1_id, v_no_score_code);
    PERFORM public.award_xp_by_action(m.player2_id, v_no_score_code);
  ELSIF m.winner_id IS NOT NULL THEN
    PERFORM public.award_xp_by_action(m.winner_id, v_won_code);
    IF m.winner_id = m.player1_id THEN
      PERFORM public.award_xp_by_action(m.player2_id, v_lost_code);
    ELSE
      PERFORM public.award_xp_by_action(m.player1_id, v_lost_code);
    END IF;
  END IF;
END;
$$;

-- 7. Naujas sportas be startinio RP (award_user_sport_rp INSERT)
CREATE OR REPLACE FUNCTION public.award_user_sport_rp(
  p_user_id uuid,
  p_sport text,
  p_earned_rp integer,
  p_event_name text DEFAULT 'Turnyras'
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row user_sports%ROWTYPE;
  v_new_rp integer;
  v_history jsonb;
BEGIN
  IF p_user_id IS NULL OR p_sport IS NULL OR p_earned_rp IS NULL OR p_earned_rp = 0 THEN
    RETURN;
  END IF;

  SELECT * INTO v_row
  FROM user_sports
  WHERE user_id = p_user_id AND sport = p_sport
  LIMIT 1;

  IF FOUND THEN
    v_new_rp := COALESCE(v_row.official_rp, 0) + p_earned_rp;
    v_history := COALESCE(v_row.rp_history, '[]'::jsonb)
      || jsonb_build_array(jsonb_build_object(
        'rp', v_new_rp,
        'date', now()::text,
        'event', p_event_name
      ));

    UPDATE user_sports
    SET official_rp = v_new_rp,
        global_score = v_new_rp,
        rp_history = v_history
    WHERE id = v_row.id;
  ELSE
    v_new_rp := p_earned_rp;
    INSERT INTO user_sports (
      user_id, sport, level, official_rp, global_score,
      matches_won, matches_lost, rp_history
    ) VALUES (
      p_user_id, p_sport, 1, v_new_rp, v_new_rp,
      0, 0,
      jsonb_build_array(jsonb_build_object(
        'rp', v_new_rp,
        'date', now()::text,
        'event', p_event_name
      ))
    );
  END IF;
END;
$$;

GRANT EXECUTE ON FUNCTION public.award_user_sport_rp(uuid, text, integer, text) TO authenticated;
