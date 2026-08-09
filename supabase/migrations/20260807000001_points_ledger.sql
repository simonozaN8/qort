-- =============================================================================
-- Points Ledger - patikimas XP/BP istorijos šaltinis
-- =============================================================================

CREATE TABLE IF NOT EXISTS public.points_ledger (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  point_type TEXT NOT NULL CHECK (point_type IN ('xp', 'bp')),
  amount INTEGER NOT NULL,
  balance_after INTEGER,
  action_code TEXT NOT NULL,
  label TEXT,
  reference_id UUID,
  reference_type TEXT,
  metadata JSONB DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_points_ledger_user_type_date
  ON public.points_ledger(user_id, point_type, created_at);

CREATE INDEX IF NOT EXISTS idx_points_ledger_reference
  ON public.points_ledger(reference_type, reference_id);

ALTER TABLE public.points_ledger ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view their own ledger entries" ON public.points_ledger;
CREATE POLICY "Users can view their own ledger entries"
  ON public.points_ledger FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

-- Insertai eina per SECURITY DEFINER RPC (bypass RLS).
-- Paliekame service_role insertui per migracijas / admin.
DROP POLICY IF EXISTS "Service role can insert ledger entries" ON public.points_ledger;
CREATE POLICY "Service role can insert ledger entries"
  ON public.points_ledger FOR INSERT
  TO service_role
  WITH CHECK (true);

COMMENT ON TABLE public.points_ledger IS
  'Immutable ledger of all XP/BP changes per user';
