-- =============================================================================
-- Active badges (turnyro medaliai) + expire cron
-- =============================================================================

CREATE OR REPLACE FUNCTION public.award_tournament_medal(
  p_user_id UUID,
  p_tournament_id UUID,
  p_position INTEGER,
  p_tournament_name TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_medal_type TEXT;
  v_badge_id UUID;
BEGIN
  IF p_user_id IS NULL OR p_tournament_id IS NULL OR p_position IS NULL THEN
    RETURN NULL;
  END IF;

  IF p_position = 1 THEN
    v_medal_type := 'gold';
  ELSIF p_position = 2 THEN
    v_medal_type := 'silver';
  ELSIF p_position = 3 THEN
    v_medal_type := 'bronze';
  ELSE
    RETURN NULL;
  END IF;

  -- Nešvaistyti dublikatų tam pačiam turnyrui
  IF EXISTS (
    SELECT 1 FROM public.active_badges
    WHERE user_id = p_user_id
      AND badge_type = 'tournament_medal'
      AND badge_data->>'tournament_id' = p_tournament_id::text
      AND is_active = TRUE
  ) THEN
    RETURN NULL;
  END IF;

  INSERT INTO public.active_badges (
    user_id, badge_type, badge_data, expires_at
  ) VALUES (
    p_user_id,
    'tournament_medal',
    jsonb_build_object(
      'position', p_position,
      'medal', v_medal_type,
      'tournament_id', p_tournament_id,
      'tournament_name', p_tournament_name
    ),
    NOW() + INTERVAL '7 days'
  )
  RETURNING id INTO v_badge_id;

  RETURN v_badge_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.award_tournament_medal(UUID, UUID, INTEGER, TEXT)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.expire_old_badges()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count INTEGER;
BEGIN
  UPDATE public.active_badges
  SET is_active = FALSE
  WHERE is_active = TRUE
    AND expires_at < NOW();

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

GRANT EXECUTE ON FUNCTION public.expire_old_badges() TO authenticated;

CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA extensions;

SELECT cron.unschedule(jobid)
FROM cron.job
WHERE jobname = 'expire_old_badges';

SELECT cron.schedule(
  'expire_old_badges',
  '0 3 * * *',
  $$SELECT public.expire_old_badges();$$
);
