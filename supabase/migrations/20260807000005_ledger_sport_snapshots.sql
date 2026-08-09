-- =============================================================================
-- points_ledger.sport + weekly_leaderboard_snapshots
-- =============================================================================

ALTER TABLE public.points_ledger
  ADD COLUMN IF NOT EXISTS sport TEXT;

-- Sport iš turnyro / blitz lobby (pagal reference)
UPDATE public.points_ledger pl
SET sport = COALESCE(
  (
    SELECT t.sport
    FROM public.matches m
    LEFT JOIN public.tournaments t ON t.id = m.tournament_id
    WHERE m.id = pl.reference_id
      AND pl.reference_type = 'match'
    LIMIT 1
  ),
  (
    SELECT bl.sport
    FROM public.blitz_lobbies bl
    WHERE bl.id = pl.reference_id
      AND pl.reference_type IN ('blitz_lobby', 'blitz_participant')
    LIMIT 1
  )
)
WHERE pl.sport IS NULL
  AND pl.reference_id IS NOT NULL;

-- Papildomai: match_details.lobby_id → blitz_lobbies.sport / match_details.sport
UPDATE public.points_ledger pl
SET sport = src.sport
FROM (
  SELECT
    m.id AS match_id,
    COALESCE(
      (
        SELECT bl.sport
        FROM public.blitz_lobbies bl
        WHERE m.match_details ? 'lobby_id'
          AND NULLIF(m.match_details->>'lobby_id', '') IS NOT NULL
          AND bl.id = (NULLIF(m.match_details->>'lobby_id', ''))::uuid
        LIMIT 1
      ),
      NULLIF(m.match_details->>'sport', '')
    ) AS sport
  FROM public.matches m
) src
WHERE pl.reference_type = 'match'
  AND pl.reference_id = src.match_id
  AND pl.sport IS NULL
  AND src.sport IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_points_ledger_user_sport_type
  ON public.points_ledger(user_id, sport, point_type);

CREATE TABLE IF NOT EXISTS public.weekly_leaderboard_snapshots (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  snapshot_date DATE NOT NULL,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  sport TEXT NOT NULL DEFAULT '',
  metric_type TEXT NOT NULL CHECK (metric_type IN ('rp', 'xp', 'bp')),
  scope TEXT NOT NULL CHECK (scope IN ('city', 'country')),
  scope_value TEXT NOT NULL DEFAULT '',
  value INTEGER NOT NULL,
  position INTEGER NOT NULL,
  total_users INTEGER NOT NULL,
  created_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE (snapshot_date, user_id, sport, metric_type, scope, scope_value)
);

CREATE INDEX IF NOT EXISTS idx_snapshots_user_lookup
  ON public.weekly_leaderboard_snapshots(user_id, snapshot_date, metric_type);

ALTER TABLE public.weekly_leaderboard_snapshots ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view all snapshots" ON public.weekly_leaderboard_snapshots;
CREATE POLICY "Users can view all snapshots"
  ON public.weekly_leaderboard_snapshots FOR SELECT
  TO authenticated
  USING (true);

DROP POLICY IF EXISTS "Service role inserts snapshots" ON public.weekly_leaderboard_snapshots;
CREATE POLICY "Service role inserts snapshots"
  ON public.weekly_leaderboard_snapshots FOR INSERT
  TO service_role
  WITH CHECK (true);

COMMENT ON TABLE public.weekly_leaderboard_snapshots IS
  'Weekly rank snapshots for position change deltas';
