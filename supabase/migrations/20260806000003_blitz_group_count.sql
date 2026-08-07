-- =============================================================================
-- QORT: Blitz Groups+Playoff — host pasirenka grupių skaičių
-- Paleiskite SQL Editor → Run
-- =============================================================================

ALTER TABLE public.blitz_lobbies
  ADD COLUMN IF NOT EXISTS group_count integer DEFAULT 2;

COMMENT ON COLUMN public.blitz_lobbies.group_count IS
  'Grupių skaičius Groups+Playoff formate (2/3/4), host pasirinkimas';
