-- =============================================================================
-- QORT: Blitz start_date / end_date + aktyvūs / planuojami / baigti
-- Paleiskite SQL Editor → Run
-- =============================================================================

ALTER TABLE public.blitz_lobbies
  ADD COLUMN IF NOT EXISTS start_date timestamptz;

ALTER TABLE public.blitz_lobbies
  ADD COLUMN IF NOT EXISTS end_date timestamptz;

UPDATE public.blitz_lobbies
SET
  start_date = COALESCE(start_date, created_at),
  end_date = COALESCE(end_date, expires_at)
WHERE start_date IS NULL OR end_date IS NULL;

CREATE INDEX IF NOT EXISTS idx_blitz_lobbies_start_date
  ON public.blitz_lobbies (start_date);

CREATE INDEX IF NOT EXISTS idx_blitz_lobbies_end_date
  ON public.blitz_lobbies (end_date);

CREATE OR REPLACE VIEW public.v_blitz_active_lobbies AS
SELECT *
FROM public.blitz_lobbies
WHERE start_date <= now()
  AND end_date > now()
  AND status IN ('open', 'in_progress');

CREATE OR REPLACE VIEW public.v_blitz_upcoming_lobbies AS
SELECT *
FROM public.blitz_lobbies
WHERE start_date > now()
  AND status IN ('open', 'in_progress');

CREATE OR REPLACE VIEW public.v_blitz_ended_lobbies AS
SELECT *
FROM public.blitz_lobbies
WHERE end_date <= now()
   OR status IN ('completed', 'cancelled', 'finished');

GRANT SELECT ON public.v_blitz_active_lobbies TO authenticated;
GRANT SELECT ON public.v_blitz_upcoming_lobbies TO authenticated;
GRANT SELECT ON public.v_blitz_ended_lobbies TO authenticated;
