-- =============================================================================
-- award_points RPC + senų RPC wrapper'iai + welcome trigger su ledger
-- =============================================================================

CREATE OR REPLACE FUNCTION public.award_points(
  p_user_id UUID,
  p_point_type TEXT,
  p_amount INTEGER,
  p_action_code TEXT,
  p_label TEXT DEFAULT NULL,
  p_reference_id UUID DEFAULT NULL,
  p_reference_type TEXT DEFAULT NULL,
  p_metadata JSONB DEFAULT '{}'::jsonb
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_new_balance INTEGER;
BEGIN
  IF p_user_id IS NULL OR p_amount IS NULL OR p_action_code IS NULL THEN
    RAISE EXCEPTION 'award_points: missing required args';
  END IF;

  IF p_point_type = 'xp' THEN
    UPDATE public.profiles
    SET
      xp = COALESCE(xp, 0) + p_amount,
      total_xp = COALESCE(total_xp, 0) + GREATEST(p_amount, 0)
    WHERE id = p_user_id
    RETURNING xp INTO v_new_balance;
  ELSIF p_point_type = 'bp' THEN
    UPDATE public.profiles
    SET blitz_points = COALESCE(blitz_points, 0) + p_amount
    WHERE id = p_user_id
    RETURNING blitz_points INTO v_new_balance;
  ELSE
    RAISE EXCEPTION 'Invalid point_type: %', p_point_type;
  END IF;

  IF v_new_balance IS NULL THEN
    RAISE EXCEPTION 'award_points: user % not found', p_user_id;
  END IF;

  INSERT INTO public.points_ledger (
    user_id, point_type, amount, balance_after,
    action_code, label, reference_id, reference_type, metadata
  ) VALUES (
    p_user_id, p_point_type, p_amount, v_new_balance,
    p_action_code, p_label, p_reference_id, p_reference_type,
    COALESCE(p_metadata, '{}'::jsonb)
  );

  RETURN jsonb_build_object(
    'success', true,
    'new_balance', v_new_balance,
    'amount', p_amount
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.award_points(
  UUID, TEXT, INTEGER, TEXT, TEXT, UUID, TEXT, JSONB
) TO authenticated;

-- Senas XP RPC — dabar rašo ir į ledger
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
  v_label text;
BEGIN
  IF p_user_id IS NULL OR p_action_code IS NULL THEN
    RETURN 0;
  END IF;

  SELECT xp_amount, description INTO v_amount, v_label
  FROM public.xp_rules
  WHERE action_code = p_action_code
  LIMIT 1;

  IF v_amount IS NULL OR v_amount = 0 THEN
    RETURN 0;
  END IF;

  PERFORM public.award_points(
    p_user_id,
    'xp',
    v_amount,
    p_action_code,
    COALESCE(v_label, p_action_code),
    NULL,
    NULL,
    jsonb_build_object('source', 'award_xp_by_action')
  );

  RETURN v_amount;
END;
$$;

GRANT EXECUTE ON FUNCTION public.award_xp_by_action(uuid, text) TO authenticated;

-- Senas BP RPC — dabar rašo ir į ledger
CREATE OR REPLACE FUNCTION public.increment_blitz_points(
  user_id_arg uuid,
  amount integer
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_code text;
  v_label text;
BEGIN
  IF user_id_arg IS NULL OR amount IS NULL OR amount = 0 THEN
    RETURN;
  END IF;

  v_code := CASE
    WHEN amount = 50 THEN 'blitz_bp_won'
    WHEN amount = 10 THEN 'blitz_bp_lost'
    WHEN amount > 0 THEN 'blitz_bp_adjust'
    ELSE 'blitz_bp_adjust'
  END;
  v_label := CASE
    WHEN amount = 50 THEN 'Blitz laimėjimas'
    WHEN amount = 10 THEN 'Blitz pralaimėjimas'
    ELSE 'BP pakeitimas'
  END;

  PERFORM public.award_points(
    user_id_arg,
    'bp',
    amount,
    v_code,
    v_label,
    NULL,
    NULL,
    jsonb_build_object('source', 'increment_blitz_points')
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.increment_blitz_points(uuid, integer) TO authenticated;

-- Welcome: profiles + ledger (be dvigubo award_points, kad nepridėtų 2x)
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.profiles (
    id, email, nickname, xp, total_xp, q_coins, onboarding_complete, blitz_points
  )
  VALUES (
    NEW.id,
    NEW.email,
    'Vartotojas',
    1000,
    1000,
    0,
    false,
    0
  )
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.points_ledger (
    user_id, point_type, amount, balance_after, action_code, label, metadata, created_at
  )
  SELECT
    NEW.id,
    'xp',
    1000,
    1000,
    'welcome_bonus',
    'Sveikas atvykęs!',
    '{"source": "handle_new_user"}'::jsonb,
    NOW()
  WHERE NOT EXISTS (
    SELECT 1 FROM public.points_ledger
    WHERE user_id = NEW.id AND action_code = 'welcome_bonus' AND point_type = 'xp'
  );

  RETURN NEW;
END;
$$;
