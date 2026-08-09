-- =============================================================================
-- get_user_position + get_position_change
-- =============================================================================

CREATE OR REPLACE FUNCTION public.get_user_position(
  p_user_id UUID,
  p_metric_type TEXT,
  p_sport TEXT DEFAULT NULL,
  p_scope TEXT DEFAULT 'country',
  p_scope_value TEXT DEFAULT 'Lietuva'
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_my_value INTEGER;
  v_position INTEGER;
  v_total INTEGER;
BEGIN
  IF p_metric_type = 'rp' THEN
    IF p_sport IS NULL OR p_sport = '' THEN
      RETURN jsonb_build_object('position', NULL, 'total', 0, 'value', 0);
    END IF;
    SELECT official_rp INTO v_my_value
    FROM public.user_sports
    WHERE user_id = p_user_id AND sport = p_sport
    LIMIT 1;
  ELSIF p_metric_type = 'xp' THEN
    SELECT xp INTO v_my_value FROM public.profiles WHERE id = p_user_id;
  ELSIF p_metric_type = 'bp' THEN
    IF p_sport IS NULL OR p_sport = '' THEN
      SELECT COALESCE(blitz_points, 0) INTO v_my_value
      FROM public.profiles WHERE id = p_user_id;
    ELSE
      SELECT COALESCE(SUM(amount), 0) INTO v_my_value
      FROM public.points_ledger
      WHERE user_id = p_user_id
        AND point_type = 'bp'
        AND sport = p_sport;
    END IF;
  ELSE
    RETURN jsonb_build_object('position', NULL, 'total', 0, 'value', 0);
  END IF;

  IF v_my_value IS NULL THEN
    RETURN jsonb_build_object('position', NULL, 'total', 0, 'value', 0);
  END IF;

  IF p_metric_type = 'rp' THEN
    IF p_scope = 'city' THEN
      SELECT COUNT(*) + 1 INTO v_position
      FROM public.user_sports us
      JOIN public.profiles p ON p.id = us.user_id
      WHERE us.sport = p_sport
        AND COALESCE(us.official_rp, 0) > v_my_value
        AND p.city = p_scope_value;

      SELECT COUNT(*) INTO v_total
      FROM public.user_sports us
      JOIN public.profiles p ON p.id = us.user_id
      WHERE us.sport = p_sport
        AND p.city = p_scope_value;
    ELSE
      SELECT COUNT(*) + 1 INTO v_position
      FROM public.user_sports us
      WHERE us.sport = p_sport
        AND COALESCE(us.official_rp, 0) > v_my_value;

      SELECT COUNT(*) INTO v_total
      FROM public.user_sports us
      WHERE us.sport = p_sport;
    END IF;
  ELSIF p_metric_type = 'xp' THEN
    IF p_scope = 'city' THEN
      SELECT COUNT(*) + 1 INTO v_position
      FROM public.profiles
      WHERE COALESCE(xp, 0) > v_my_value AND city = p_scope_value;
      SELECT COUNT(*) INTO v_total
      FROM public.profiles WHERE city = p_scope_value;
    ELSE
      SELECT COUNT(*) + 1 INTO v_position
      FROM public.profiles WHERE COALESCE(xp, 0) > v_my_value;
      SELECT COUNT(*) INTO v_total FROM public.profiles;
    END IF;
  ELSIF p_metric_type = 'bp' THEN
    IF p_sport IS NULL OR p_sport = '' THEN
      IF p_scope = 'city' THEN
        SELECT COUNT(*) + 1 INTO v_position
        FROM public.profiles
        WHERE COALESCE(blitz_points, 0) > v_my_value AND city = p_scope_value;
        SELECT COUNT(*) INTO v_total
        FROM public.profiles WHERE city = p_scope_value;
      ELSE
        SELECT COUNT(*) + 1 INTO v_position
        FROM public.profiles WHERE COALESCE(blitz_points, 0) > v_my_value;
        SELECT COUNT(*) INTO v_total FROM public.profiles;
      END IF;
    ELSE
      WITH bp_by_user AS (
        SELECT pl.user_id, SUM(pl.amount) AS total_bp
        FROM public.points_ledger pl
        JOIN public.profiles p ON p.id = pl.user_id
        WHERE pl.point_type = 'bp'
          AND pl.sport = p_sport
          AND (p_scope <> 'city' OR p.city = p_scope_value)
        GROUP BY pl.user_id
      )
      SELECT COUNT(*) + 1 INTO v_position
      FROM bp_by_user WHERE total_bp > v_my_value;

      WITH bp_by_user AS (
        SELECT pl.user_id
        FROM public.points_ledger pl
        JOIN public.profiles p ON p.id = pl.user_id
        WHERE pl.point_type = 'bp'
          AND pl.sport = p_sport
          AND (p_scope <> 'city' OR p.city = p_scope_value)
        GROUP BY pl.user_id
      )
      SELECT COUNT(*) INTO v_total FROM bp_by_user;
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'position', v_position,
    'total', COALESCE(v_total, 0),
    'value', v_my_value
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_user_position(UUID, TEXT, TEXT, TEXT, TEXT)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.get_position_change(
  p_user_id UUID,
  p_metric_type TEXT,
  p_sport TEXT DEFAULT NULL,
  p_scope TEXT DEFAULT 'country',
  p_scope_value TEXT DEFAULT 'Lietuva'
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_current INTEGER;
  v_previous INTEGER;
  v_sport TEXT := COALESCE(p_sport, '');
  v_scope_value TEXT := COALESCE(p_scope_value, '');
BEGIN
  SELECT (public.get_user_position(
    p_user_id, p_metric_type, p_sport, p_scope, p_scope_value
  )->>'position')::int
  INTO v_current;

  SELECT position INTO v_previous
  FROM public.weekly_leaderboard_snapshots
  WHERE user_id = p_user_id
    AND metric_type = p_metric_type
    AND sport = v_sport
    AND scope = p_scope
    AND scope_value = v_scope_value
    AND snapshot_date < (CURRENT_DATE - INTERVAL '3 days')
  ORDER BY snapshot_date DESC
  LIMIT 1;

  RETURN jsonb_build_object(
    'current', v_current,
    'previous', v_previous,
    'change', CASE
      WHEN v_previous IS NULL OR v_current IS NULL THEN 0
      ELSE v_previous - v_current
    END
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_position_change(UUID, TEXT, TEXT, TEXT, TEXT)
  TO authenticated;
