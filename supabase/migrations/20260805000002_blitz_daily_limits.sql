-- =============================================================================
-- QORT: Blitz dienos limito anti-farming
-- Paleiskite SQL Editor → Run
-- =============================================================================

CREATE TABLE IF NOT EXISTS public.blitz_daily_limits (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  date date NOT NULL,
  lobbies_created integer NOT NULL DEFAULT 0,
  premium_paid boolean NOT NULL DEFAULT false,
  premium_paid_at timestamptz,
  premium_amount_eur numeric,
  UNIQUE (user_id, date)
);

CREATE INDEX IF NOT EXISTS idx_blitz_daily_user_date
  ON public.blitz_daily_limits (user_id, date);

ALTER TABLE public.blitz_daily_limits ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "user_view_own_limits" ON public.blitz_daily_limits;
CREATE POLICY "user_view_own_limits" ON public.blitz_daily_limits
  FOR SELECT TO authenticated
  USING (user_id = auth.uid());

DROP POLICY IF EXISTS "user_manage_own_limits" ON public.blitz_daily_limits;
CREATE POLICY "user_manage_own_limits" ON public.blitz_daily_limits
  FOR ALL TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

-- Helper: ar gali kurti šiandien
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

CREATE OR REPLACE FUNCTION public.increment_blitz_daily_count(p_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO blitz_daily_limits (user_id, date, lobbies_created)
  VALUES (p_user_id, CURRENT_DATE, 1)
  ON CONFLICT (user_id, date) DO UPDATE
  SET lobbies_created = blitz_daily_limits.lobbies_created + 1;
END;
$$;

CREATE OR REPLACE FUNCTION public.mark_blitz_daily_premium(
  p_user_id uuid,
  p_amount numeric
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO blitz_daily_limits (
    user_id, date, lobbies_created, premium_paid, premium_paid_at, premium_amount_eur
  )
  VALUES (p_user_id, CURRENT_DATE, 0, true, now(), p_amount)
  ON CONFLICT (user_id, date) DO UPDATE
  SET premium_paid = true,
      premium_paid_at = now(),
      premium_amount_eur = p_amount;
END;
$$;

GRANT EXECUTE ON FUNCTION public.can_create_blitz_lobby(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.increment_blitz_daily_count(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.mark_blitz_daily_premium(uuid, numeric) TO authenticated;
