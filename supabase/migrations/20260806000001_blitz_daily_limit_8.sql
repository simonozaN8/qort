-- =============================================================================
-- QORT: Blitz dienos premium limito padidinimas 5 → 8
-- Paleiskite SQL Editor → Run
-- =============================================================================

CREATE OR REPLACE FUNCTION public.can_create_blitz_lobby(p_user_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_today date := CURRENT_DATE;
  v_row blitz_daily_limits%ROWTYPE;
  v_max_free integer := 1;
  v_max_premium integer := 8;
  v_is_super_admin boolean;
BEGIN
  SELECT is_super_admin INTO v_is_super_admin
  FROM profiles WHERE id = p_user_id;

  IF v_is_super_admin = true THEN
    RETURN jsonb_build_object(
      'can_create', true,
      'requires_payment', false,
      'reason', 'super_admin'
    );
  END IF;

  SELECT * INTO v_row FROM blitz_daily_limits
  WHERE user_id = p_user_id AND date = v_today;

  IF NOT FOUND THEN
    INSERT INTO blitz_daily_limits (user_id, date, lobbies_created)
    VALUES (p_user_id, v_today, 0)
    RETURNING * INTO v_row;
  END IF;

  IF NOT v_row.premium_paid THEN
    IF v_row.lobbies_created < v_max_free THEN
      RETURN jsonb_build_object(
        'can_create', true,
        'requires_payment', false,
        'lobbies_today', v_row.lobbies_created,
        'max_free', v_max_free
      );
    ELSE
      RETURN jsonb_build_object(
        'can_create', false,
        'requires_payment', true,
        'payment_amount_eur', 10,
        'lobbies_today', v_row.lobbies_created,
        'max_free', v_max_free,
        'max_premium', v_max_premium
      );
    END IF;
  ELSE
    IF v_row.lobbies_created < v_max_premium THEN
      RETURN jsonb_build_object(
        'can_create', true,
        'requires_payment', false,
        'lobbies_today', v_row.lobbies_created,
        'max_premium', v_max_premium
      );
    ELSE
      RETURN jsonb_build_object(
        'can_create', false,
        'requires_payment', false,
        'reason', 'max_reached',
        'lobbies_today', v_row.lobbies_created,
        'max_premium', v_max_premium
      );
    END IF;
  END IF;
END;
$$;
