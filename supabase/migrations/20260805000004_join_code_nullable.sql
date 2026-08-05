-- =============================================================================
-- QORT: Atviriems Blitz lobby join_code nereikalingas → nullable
-- Paleiskite SQL Editor → Run
-- =============================================================================

ALTER TABLE public.blitz_lobbies
  ALTER COLUMN join_code DROP NOT NULL;
