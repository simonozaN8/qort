-- =============================================================================
-- Achievements v2: remove L3/Elite, update reward_xp, top-up unlocked users
-- =============================================================================

-- 1. Pašalinti Level 3 ir Elite
DELETE FROM public.user_achievements
WHERE achievement_id IN ('level_3', 'level_5');

DELETE FROM public.achievements
WHERE id IN ('level_3', 'level_5');

-- Panaikinti XP už šiuos apdovanojimus (jei buvo)
DELETE FROM public.points_ledger
WHERE action_code IN (
  'achievement_level_3',
  'achievement_level_5',
  'achievement_level_3_topup',
  'achievement_level_5_topup'
)
AND point_type = 'xp';

-- Perskaičiuoti profiles.xp po ištrynimo
UPDATE public.profiles
SET
  xp = (
    SELECT COALESCE(SUM(amount), 0)
    FROM public.points_ledger
    WHERE user_id = profiles.id AND point_type = 'xp'
  ),
  total_xp = (
    SELECT COALESCE(SUM(amount), 0)
    FROM public.points_ledger
    WHERE user_id = profiles.id AND point_type = 'xp' AND amount > 0
  );

-- 2. Atnaujinti reward_xp
UPDATE public.achievements SET reward_xp = 1000 WHERE id = 'first_login';
UPDATE public.achievements SET reward_xp = 100 WHERE id = 'profile_complete';
UPDATE public.achievements SET reward_xp = 50 WHERE id = 'first_match';
UPDATE public.achievements SET reward_xp = 50 WHERE id = 'first_win';
UPDATE public.achievements SET reward_xp = 100 WHERE id = 'first_tournament';
UPDATE public.achievements SET reward_xp = 100 WHERE id = 'first_blitz';
UPDATE public.achievements SET reward_xp = 200 WHERE id = 'matches_10';
UPDATE public.achievements SET reward_xp = 300 WHERE id = 'matches_50';
UPDATE public.achievements SET reward_xp = 500 WHERE id = 'matches_100';
UPDATE public.achievements SET reward_xp = 50 WHERE id = 'streak_3';
UPDATE public.achievements SET reward_xp = 200 WHERE id = 'streak_5';
UPDATE public.achievements SET reward_xp = 500 WHERE id = 'streak_10';
UPDATE public.achievements SET reward_xp = 200 WHERE id = 'tournament_5';
UPDATE public.achievements SET reward_xp = 250 WHERE id = 'tournament_winner';
UPDATE public.achievements SET reward_xp = 100 WHERE id = 'tournament_top3';
UPDATE public.achievements SET reward_xp = 100 WHERE id = 'blitz_organizer';
UPDATE public.achievements SET reward_xp = 100 WHERE id = 'blitz_champion';
UPDATE public.achievements SET reward_xp = 250 WHERE id = 'multi_sport';
UPDATE public.achievements SET reward_xp = 250 WHERE id = 'all_modes';
UPDATE public.achievements SET reward_xp = 100 WHERE id = 'xp_1000';
UPDATE public.achievements SET reward_xp = 100 WHERE id = 'xp_5000';
UPDATE public.achievements SET reward_xp = 250 WHERE id = 'xp_10000';

-- 3. Perskaičiuoti anksčiau atrakintus — primokėti skirtumą
DO $$
DECLARE
  r RECORD;
  old_amount INTEGER;
  new_amount INTEGER;
  diff INTEGER;
BEGIN
  FOR r IN
    SELECT ua.user_id, ua.achievement_id, a.reward_xp AS new_reward
    FROM public.user_achievements ua
    JOIN public.achievements a ON a.id = ua.achievement_id
    WHERE a.reward_xp > 0
  LOOP
    SELECT COALESCE(SUM(amount), 0) INTO old_amount
    FROM public.points_ledger
    WHERE user_id = r.user_id
      AND point_type = 'xp'
      AND action_code IN (
        'achievement_' || r.achievement_id,
        'achievement_' || r.achievement_id || '_topup'
      );

    new_amount := r.new_reward;
    diff := new_amount - old_amount;

    IF diff > 0 THEN
      PERFORM public.award_points(
        r.user_id,
        'xp',
        diff,
        'achievement_' || r.achievement_id || '_topup',
        'Apdovanojimo bonus atnaujinimas',
        NULL,
        'achievement',
        jsonb_build_object('achievement_id', r.achievement_id, 'topup', true)
      );
    END IF;
  END LOOP;
END $$;
