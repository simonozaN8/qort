-- =============================================================================
-- Weekly leaderboard snapshot + pg_cron
-- =============================================================================

CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA extensions;

CREATE OR REPLACE FUNCTION public.run_weekly_snapshot()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_snapshot_date DATE := CURRENT_DATE;
  v_count INTEGER := 0;
  v_n INTEGER;
BEGIN
  -- XP (country)
  INSERT INTO public.weekly_leaderboard_snapshots (
    snapshot_date, user_id, sport, metric_type, scope, scope_value,
    value, position, total_users
  )
  SELECT
    v_snapshot_date,
    p.id,
    '',
    'xp',
    'country',
    'Lietuva',
    COALESCE(p.xp, 0),
    (SELECT COUNT(*) + 1 FROM public.profiles p2
     WHERE COALESCE(p2.xp, 0) > COALESCE(p.xp, 0)),
    (SELECT COUNT(*) FROM public.profiles)
  FROM public.profiles p
  ON CONFLICT (snapshot_date, user_id, sport, metric_type, scope, scope_value)
  DO NOTHING;

  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_count := v_count + v_n;

  -- BP bendras (country)
  INSERT INTO public.weekly_leaderboard_snapshots (
    snapshot_date, user_id, sport, metric_type, scope, scope_value,
    value, position, total_users
  )
  SELECT
    v_snapshot_date,
    p.id,
    '',
    'bp',
    'country',
    'Lietuva',
    COALESCE(p.blitz_points, 0),
    (SELECT COUNT(*) + 1 FROM public.profiles p2
     WHERE COALESCE(p2.blitz_points, 0) > COALESCE(p.blitz_points, 0)),
    (SELECT COUNT(*) FROM public.profiles)
  FROM public.profiles p
  ON CONFLICT (snapshot_date, user_id, sport, metric_type, scope, scope_value)
  DO NOTHING;

  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_count := v_count + v_n;

  -- RP per sportą (country)
  INSERT INTO public.weekly_leaderboard_snapshots (
    snapshot_date, user_id, sport, metric_type, scope, scope_value,
    value, position, total_users
  )
  SELECT
    v_snapshot_date,
    us.user_id,
    us.sport,
    'rp',
    'country',
    'Lietuva',
    COALESCE(us.official_rp, 0),
    (SELECT COUNT(*) + 1 FROM public.user_sports us2
     WHERE us2.sport = us.sport
       AND COALESCE(us2.official_rp, 0) > COALESCE(us.official_rp, 0)),
    (SELECT COUNT(*) FROM public.user_sports us2 WHERE us2.sport = us.sport)
  FROM public.user_sports us
  WHERE us.sport IS NOT NULL AND us.sport <> ''
  ON CONFLICT (snapshot_date, user_id, sport, metric_type, scope, scope_value)
  DO NOTHING;

  GET DIAGNOSTICS v_n = ROW_COUNT;
  v_count := v_count + v_n;

  RETURN v_count;
END;
$$;

GRANT EXECUTE ON FUNCTION public.run_weekly_snapshot() TO authenticated;

-- Cron: sekmadienį 03:00 UTC
SELECT cron.unschedule(jobid)
FROM cron.job
WHERE jobname = 'weekly_leaderboard_snapshot';

SELECT cron.schedule(
  'weekly_leaderboard_snapshot',
  '0 3 * * 0',
  $$SELECT public.run_weekly_snapshot();$$
);

-- Pirmas snapshot dabar
SELECT public.run_weekly_snapshot();
