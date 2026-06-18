-- Blitz lobby visibility: open (public list) | closed (join code / QR only)
ALTER TABLE public.blitz_lobbies
  ADD COLUMN IF NOT EXISTS visibility text DEFAULT 'open';

ALTER TABLE public.blitz_lobbies
  DROP CONSTRAINT IF EXISTS blitz_lobbies_visibility_check;

ALTER TABLE public.blitz_lobbies
  ADD CONSTRAINT blitz_lobbies_visibility_check
  CHECK (visibility IN ('open', 'closed'));

CREATE INDEX IF NOT EXISTS idx_blitz_lobbies_visibility
  ON public.blitz_lobbies (visibility);
