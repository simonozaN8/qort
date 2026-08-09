-- =============================================================================
-- Display name helpers + get_user_public_profile v3
-- profiles laukai: name, surname, nickname (NE first_name/last_name)
-- =============================================================================
-- Pastaba: 20260808000006 jau užimtas (user_profile_view_v2) — šis failas 00007.
-- =============================================================================

CREATE OR REPLACE FUNCTION public.format_short_name(
  p_first_name TEXT,
  p_last_name TEXT,
  p_nickname TEXT DEFAULT NULL
)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
BEGIN
  IF p_first_name IS NOT NULL AND TRIM(p_first_name) <> '' THEN
    IF p_last_name IS NOT NULL AND TRIM(p_last_name) <> '' THEN
      RETURN TRIM(p_first_name) || ' ' || UPPER(LEFT(TRIM(p_last_name), 1)) || '.';
    END IF;
    RETURN TRIM(p_first_name);
  END IF;

  RETURN COALESCE(NULLIF(TRIM(p_nickname), ''), 'Anonimas');
END;
$$;

CREATE OR REPLACE FUNCTION public.format_full_name(
  p_first_name TEXT,
  p_last_name TEXT,
  p_nickname TEXT DEFAULT NULL
)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
BEGIN
  IF p_first_name IS NOT NULL AND TRIM(p_first_name) <> '' THEN
    IF p_last_name IS NOT NULL AND TRIM(p_last_name) <> '' THEN
      RETURN TRIM(p_first_name) || ' ' || TRIM(p_last_name);
    END IF;
    RETURN TRIM(p_first_name);
  END IF;

  RETURN COALESCE(NULLIF(TRIM(p_nickname), ''), 'Anonimas');
END;
$$;

DROP FUNCTION IF EXISTS public.get_user_public_profile(UUID, UUID);

CREATE OR REPLACE FUNCTION public.get_user_public_profile(
  p_target_user_id UUID,
  p_viewer_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_result JSONB;
  v_profile RECORD;
  v_visibility TEXT;
  v_show_stats BOOLEAN;
  v_show_rp_chart BOOLEAN;
  v_show_phone BOOLEAN;
  v_show_email BOOLEAN;
  v_show_sport_levels BOOLEAN;
  v_allow_others_add_me BOOLEAN;
  v_display_name TEXT;
  v_full_name TEXT;
BEGIN
  SELECT * INTO v_profile
  FROM public.profiles
  WHERE id = p_target_user_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'user_not_found');
  END IF;

  -- profiles: name + surname
  v_display_name := public.format_short_name(
    v_profile.name, v_profile.surname, v_profile.nickname
  );
  v_full_name := public.format_full_name(
    v_profile.name, v_profile.surname, v_profile.nickname
  );

  SELECT
    COALESCE(profile_visibility, 'public'),
    COALESCE(show_stats, TRUE),
    COALESCE(show_rp_chart, TRUE),
    COALESCE(show_phone, FALSE),
    COALESCE(show_email, FALSE),
    COALESCE(show_sport_levels, TRUE),
    COALESCE(allow_others_add_me, TRUE)
  INTO
    v_visibility,
    v_show_stats,
    v_show_rp_chart,
    v_show_phone,
    v_show_email,
    v_show_sport_levels,
    v_allow_others_add_me
  FROM public.user_privacy_settings
  WHERE user_id = p_target_user_id;

  IF NOT FOUND THEN
    v_visibility := 'public';
    v_show_stats := TRUE;
    v_show_rp_chart := TRUE;
    v_show_phone := FALSE;
    v_show_email := FALSE;
    v_show_sport_levels := TRUE;
    v_allow_others_add_me := TRUE;
  END IF;

  IF v_visibility = 'private'
     AND p_viewer_id IS DISTINCT FROM p_target_user_id THEN
    RETURN jsonb_build_object(
      'error', 'private_profile',
      'id', v_profile.id,
      'nickname', COALESCE(NULLIF(TRIM(v_profile.nickname), ''), 'Anonimas'),
      'display_name', v_display_name,
      'full_name', v_full_name,
      'photo_url', v_profile.photo_url,
      'city', v_profile.city
    );
  END IF;

  v_result := jsonb_build_object(
    'id', v_profile.id,
    'nickname', COALESCE(NULLIF(TRIM(v_profile.nickname), ''), 'Anonimas'),
    'display_name', v_display_name,
    'full_name', v_full_name,
    'photo_url', v_profile.photo_url,
    'city', v_profile.city,
    'profile_visibility', v_visibility,
    'xp', COALESCE(v_profile.xp, 0),
    'blitz_points', COALESCE(v_profile.blitz_points, 0),
    'created_at', v_profile.created_at,
    'show_stats', v_show_stats,
    'show_rp_chart', v_show_rp_chart,
    'show_sport_levels', v_show_sport_levels,
    'allow_others_add_me', v_allow_others_add_me
  );

  IF v_show_phone AND v_profile.phone IS NOT NULL AND TRIM(v_profile.phone) <> '' THEN
    v_result := v_result || jsonb_build_object('phone', v_profile.phone);
  END IF;

  IF v_show_email
     AND v_profile.contact_email IS NOT NULL
     AND TRIM(v_profile.contact_email) <> '' THEN
    v_result := v_result || jsonb_build_object('email', v_profile.contact_email);
  END IF;

  IF v_show_sport_levels THEN
    v_result := v_result || jsonb_build_object(
      'sports', COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'sport', us.sport,
            'level', us.level,
            'level_name', COALESCE(
              (
                SELECT elem->>'name'
                FROM jsonb_array_elements(
                  COALESCE(sc.levels_config, '[]'::jsonb)
                ) elem
                WHERE (elem->>'level_value')::int = us.level
                LIMIT 1
              ),
              'Lygis ' || us.level::text
            ),
            'official_rp', us.official_rp
          )
          ORDER BY us.sport
        )
        FROM public.user_sports us
        LEFT JOIN public.sports_catalog sc ON sc.name = us.sport
        WHERE us.user_id = p_target_user_id
      ), '[]'::jsonb)
    );
  ELSE
    v_result := v_result || jsonb_build_object('sports', '[]'::jsonb);
  END IF;

  v_result := v_result || jsonb_build_object(
    'active_badges', COALESCE((
      SELECT jsonb_agg(badge_row.obj ORDER BY badge_row.earned_at DESC)
      FROM (
        SELECT
          jsonb_build_object(
            'badge_type', ab.badge_type,
            'badge_data', ab.badge_data,
            'expires_at', ab.expires_at,
            'earned_at', ab.earned_at
          ) AS obj,
          ab.earned_at
        FROM public.active_badges ab
        WHERE ab.user_id = p_target_user_id
          AND ab.is_active = TRUE
          AND ab.expires_at > NOW()
      ) badge_row
    ), '[]'::jsonb)
  );

  RETURN v_result;
END;
$$;

GRANT EXECUTE ON FUNCTION public.format_short_name(TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.format_full_name(TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_user_public_profile(UUID, UUID) TO authenticated;
