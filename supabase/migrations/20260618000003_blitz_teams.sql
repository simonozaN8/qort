-- Blitz komandos: team_creation_mode, match_format, blitz_teams, team_id ant dalyvių

-- 1. Papildomi stulpeliai blitz_lobbies
ALTER TABLE public.blitz_lobbies
  ADD COLUMN IF NOT EXISTS team_creation_mode text DEFAULT 'auto';

ALTER TABLE public.blitz_lobbies
  DROP CONSTRAINT IF EXISTS blitz_lobbies_team_creation_mode_check;

ALTER TABLE public.blitz_lobbies
  ADD CONSTRAINT blitz_lobbies_team_creation_mode_check
  CHECK (team_creation_mode IN ('auto', 'manual', 'arrived_together'));

ALTER TABLE public.blitz_lobbies
  ADD COLUMN IF NOT EXISTS match_format text DEFAULT 'round_robin';

ALTER TABLE public.blitz_lobbies
  DROP CONSTRAINT IF EXISTS blitz_lobbies_match_format_check;

ALTER TABLE public.blitz_lobbies
  ADD CONSTRAINT blitz_lobbies_match_format_check
  CHECK (match_format IN ('round_robin', 'single_elimination'));

-- 2. Komandų lentelė
CREATE TABLE IF NOT EXISTS public.blitz_teams (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  lobby_id uuid NOT NULL REFERENCES public.blitz_lobbies(id) ON DELETE CASCADE,
  team_number integer NOT NULL,
  name text NOT NULL,
  created_at timestamptz DEFAULT now(),
  UNIQUE (lobby_id, team_number)
);

CREATE INDEX IF NOT EXISTS idx_blitz_teams_lobby
  ON public.blitz_teams (lobby_id);

-- 3. team_id ant blitz_participants
ALTER TABLE public.blitz_participants
  ADD COLUMN IF NOT EXISTS team_id uuid REFERENCES public.blitz_teams(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS idx_blitz_participants_team
  ON public.blitz_participants (team_id);

-- 4. RLS
ALTER TABLE public.blitz_teams ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "anyone_read_blitz_teams" ON public.blitz_teams;
CREATE POLICY "anyone_read_blitz_teams" ON public.blitz_teams
  FOR SELECT TO authenticated
  USING (true);

DROP POLICY IF EXISTS "host_manage_blitz_teams" ON public.blitz_teams;
CREATE POLICY "host_manage_blitz_teams" ON public.blitz_teams
  FOR ALL TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.blitz_lobbies bl
      WHERE bl.id = lobby_id AND bl.host_id = auth.uid()
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.blitz_lobbies bl
      WHERE bl.id = lobby_id AND bl.host_id = auth.uid()
    )
  );

-- 5. Realtime (ignoruok klaidą jei jau pridėta)
DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE public.blitz_teams;
EXCEPTION
  WHEN duplicate_object THEN NULL;
END $$;
