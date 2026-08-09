-- =============================================================================
-- Auto-badge: unlock'inus achievement → active_badge (pagal tier trukmę)
-- =============================================================================

CREATE OR REPLACE FUNCTION public.get_badge_duration_days(p_tier TEXT)
RETURNS INTEGER
LANGUAGE plpgsql
IMMUTABLE
AS $$
BEGIN
  RETURN CASE p_tier
    WHEN 'gold' THEN 14
    WHEN 'silver' THEN 7
    WHEN 'bronze' THEN 3
    ELSE 3
  END;
END;
$$;

CREATE OR REPLACE FUNCTION public.on_achievement_unlocked()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tier TEXT;
  v_name TEXT;
  v_icon TEXT;
  v_days INTEGER;
BEGIN
  SELECT tier, name, icon INTO v_tier, v_name, v_icon
  FROM public.achievements
  WHERE id = NEW.achievement_id;

  IF v_tier IS NULL THEN
    RETURN NEW;
  END IF;

  v_days := public.get_badge_duration_days(v_tier);

  INSERT INTO public.active_badges (
    user_id, badge_type, badge_data, expires_at
  ) VALUES (
    NEW.user_id,
    'achievement',
    jsonb_build_object(
      'achievement_id', NEW.achievement_id,
      'name', v_name,
      'icon', v_icon,
      'tier', v_tier
    ),
    NOW() + (v_days || ' days')::interval
  );

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trigger_achievement_badge ON public.user_achievements;
CREATE TRIGGER trigger_achievement_badge
  AFTER INSERT ON public.user_achievements
  FOR EACH ROW
  EXECUTE FUNCTION public.on_achievement_unlocked();

-- BACKFILL: badge'ai esamiems atrakintiems (šviežia trukmė nuo migracijos,
-- kad vartotojai iškart matytų prie avataro)
INSERT INTO public.active_badges (
  user_id, badge_type, badge_data, expires_at, earned_at
)
SELECT
  ua.user_id,
  'achievement',
  jsonb_build_object(
    'achievement_id', ua.achievement_id,
    'name', a.name,
    'icon', a.icon,
    'tier', a.tier
  ),
  NOW() + (public.get_badge_duration_days(a.tier) || ' days')::interval,
  ua.unlocked_at
FROM public.user_achievements ua
JOIN public.achievements a ON a.id = ua.achievement_id
WHERE NOT EXISTS (
  SELECT 1 FROM public.active_badges ab
  WHERE ab.user_id = ua.user_id
    AND ab.badge_type = 'achievement'
    AND ab.badge_data->>'achievement_id' = ua.achievement_id
    AND ab.is_active = TRUE
    AND ab.expires_at > NOW()
);
