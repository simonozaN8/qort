-- =============================================================================
-- QORT: Blitz lobby lokacija (miestas, aikštelė, pastabos)
-- Paleiskite SQL Editor → Run
-- =============================================================================

ALTER TABLE public.blitz_lobbies
  ADD COLUMN IF NOT EXISTS city text;

ALTER TABLE public.blitz_lobbies
  ADD COLUMN IF NOT EXISTS venue text;

ALTER TABLE public.blitz_lobbies
  ADD COLUMN IF NOT EXISTS location_notes text;

CREATE INDEX IF NOT EXISTS idx_blitz_lobbies_city
  ON public.blitz_lobbies (city);
