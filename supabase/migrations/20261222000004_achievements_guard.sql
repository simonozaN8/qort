-- =============================================================================
-- Saugumas (F dalis): pasiekimų atlygis skiriamas tik vieną kartą.
--
-- Kas buvo produkcijoje (2026-12-21):
--   * check_user_achievements pirma tikrina, ar pasiekimas jau gautas, tada
--     daro INSERT ... ON CONFLICT DO NOTHING ir VISADA skiria XP/BP. Keli
--     lygiagretūs kvietimai visi praeina patikrą, o atlygis skiriamas
--     kiekvienam (pvz. first_login 1000 XP × užklausų skaičius).
--   * check_user_achievements ir get_user_achievements be SET search_path,
--     EXECUTE turėjo anon.
--
-- Pakeista tik: atlygis skiriamas tik jei INSERT tikrai įrašė eilutę;
-- SET search_path; EXECUTE tik authenticated. Kita logika nepakeista.
-- Kvietimas kitam vartotojui paliktas (turnyro organizatorius tikrina
-- prizininkų pasiekimus) — atrakinama tik tai, kas jau užsidirbta.
-- =============================================================================

CREATE OR REPLACE FUNCTION public.check_user_achievements(p_user_id uuid)
 RETURNS TABLE(out_achievement_id text, out_was_unlocked boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  a RECORD;
  v_criteria_type TEXT;
  v_count_needed INTEGER;
  v_actual_count INTEGER;
  v_meets_criteria BOOLEAN;
  v_already_has BOOLEAN;
  v_inserted INTEGER;
BEGIN
  FOR a IN SELECT * FROM achievements LOOP
    v_criteria_type := a.criteria->>'type';
    v_meets_criteria := FALSE;
    
    SELECT EXISTS(
      SELECT 1 FROM user_achievements 
      WHERE user_id = p_user_id AND achievement_id = a.id
    ) INTO v_already_has;
    
    IF v_already_has THEN
      CONTINUE;
    END IF;
    
    IF v_criteria_type = 'welcome' THEN
      v_meets_criteria := TRUE;
      
    ELSIF v_criteria_type = 'profile_complete' THEN
      SELECT EXISTS(
        SELECT 1 FROM profiles p
        WHERE p.id = p_user_id 
          AND p.photo_url IS NOT NULL 
          AND p.city IS NOT NULL 
          AND p.city != ''
          AND (SELECT COUNT(*) FROM user_sports WHERE user_id = p.id) >= 1
      ) INTO v_meets_criteria;
      
    ELSIF v_criteria_type = 'match_count' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(*) INTO v_actual_count
      FROM matches
      WHERE (player1_id = p_user_id OR player2_id = p_user_id)
        AND status = 'completed';
      v_meets_criteria := v_actual_count >= v_count_needed;
      
    ELSIF v_criteria_type = 'wins_count' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(*) INTO v_actual_count
      FROM matches
      WHERE winner_id = p_user_id AND status = 'completed';
      v_meets_criteria := v_actual_count >= v_count_needed;
      
    ELSIF v_criteria_type = 'tournament_count' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(*) INTO v_actual_count
      FROM tournament_participants
      WHERE user_id = p_user_id;
      v_meets_criteria := v_actual_count >= v_count_needed;
      
    ELSIF v_criteria_type = 'blitz_count' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(*) INTO v_actual_count
      FROM blitz_participants
      WHERE user_id = p_user_id;
      v_meets_criteria := v_actual_count >= v_count_needed;
      
    ELSIF v_criteria_type = 'blitz_created' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(*) INTO v_actual_count
      FROM blitz_lobbies
      WHERE host_id = p_user_id;
      v_meets_criteria := v_actual_count >= v_count_needed;
      
    ELSIF v_criteria_type = 'xp_total' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT xp INTO v_actual_count FROM profiles WHERE id = p_user_id;
      v_meets_criteria := v_actual_count >= v_count_needed;
      
    ELSIF v_criteria_type = 'different_sports' THEN
      v_count_needed := (a.criteria->>'count')::int;
      SELECT COUNT(DISTINCT sport) INTO v_actual_count
      FROM user_sports WHERE user_id = p_user_id;
      v_meets_criteria := v_actual_count >= v_count_needed;
      
    ELSIF v_criteria_type = 'tournament_win' 
       OR v_criteria_type = 'tournament_top' THEN
      SELECT EXISTS(
        SELECT 1 FROM tournament_participants
        WHERE user_id = p_user_id 
          AND final_place IS NOT NULL 
          AND final_place <= (a.criteria->>'position')::int
      ) INTO v_meets_criteria;
      
    ELSIF v_criteria_type = 'all_modes' THEN
      SELECT (
        EXISTS(SELECT 1 FROM matches m 
          WHERE (m.player1_id = p_user_id OR m.player2_id = p_user_id) 
            AND m.tournament_id IS NOT NULL)
        AND EXISTS(SELECT 1 FROM matches m 
          WHERE (m.player1_id = p_user_id OR m.player2_id = p_user_id) 
            AND m.tournament_id IS NULL 
            AND (m.match_details->>'match_type') IS DISTINCT FROM 'blitz')
        AND EXISTS(SELECT 1 FROM matches m 
          WHERE (m.player1_id = p_user_id OR m.player2_id = p_user_id) 
            AND (m.match_details->>'match_type') = 'blitz')
        AND EXISTS(SELECT 1 FROM external_records 
          WHERE user_id = p_user_id)
      ) INTO v_meets_criteria;
    END IF;
    
    IF v_meets_criteria THEN
      INSERT INTO user_achievements (user_id, achievement_id)
      VALUES (p_user_id, a.id)
      ON CONFLICT (user_id, achievement_id) DO NOTHING;

      -- Lygiagretus kvietimas jau įrašė šį pasiekimą: atlygio dar kartą neskiriame.
      GET DIAGNOSTICS v_inserted = ROW_COUNT;
      IF v_inserted = 0 THEN
        CONTINUE;
      END IF;
      
      IF a.reward_xp > 0 THEN
        PERFORM award_points(
          p_user_id, 'xp', a.reward_xp, 
          'achievement_' || a.id, 
          'Pasiekimas: ' || a.name, 
          NULL, 'achievement',
          jsonb_build_object('achievement_id', a.id)
        );
      END IF;
      
      IF a.reward_bp > 0 THEN
        PERFORM award_points(
          p_user_id, 'bp', a.reward_bp, 
          'achievement_' || a.id, 
          'Pasiekimas: ' || a.name, 
          NULL, 'achievement',
          jsonb_build_object('achievement_id', a.id)
        );
      END IF;
      
      out_achievement_id := a.id;
      out_was_unlocked := TRUE;
      RETURN NEXT;
    END IF;
  END LOOP;
  
  RETURN;
END;
$function$;

ALTER FUNCTION public.get_user_achievements(uuid) SET search_path = public;

REVOKE EXECUTE ON FUNCTION public.check_user_achievements(uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.get_user_achievements(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.check_user_achievements(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_user_achievements(uuid) TO authenticated;

-- Trigerio funkcija — tiesiogiai kviesti nereikia niekam
REVOKE EXECUTE ON FUNCTION public.on_achievement_unlocked() FROM PUBLIC, anon, authenticated;
