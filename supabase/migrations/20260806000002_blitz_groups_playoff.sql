-- =============================================================================
-- QORT: Blitz Groups + Playoff
-- group_advance_count — kiek iš kiekvienos grupės pereina į playoff
-- match_details jsonb: group_num, is_playoff, is_group_stage
-- Paleiskite SQL Editor → Run
-- =============================================================================

ALTER TABLE public.blitz_lobbies
  ADD COLUMN IF NOT EXISTS group_advance_count integer DEFAULT 2;

COMMENT ON COLUMN public.blitz_lobbies.group_advance_count IS
  'Kiek žaidėjų/komandų iš kiekvienos grupės pereina į playoff (groups_playoff)';
