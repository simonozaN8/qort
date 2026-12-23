-- =============================================================================
-- QORT: Komandos narystė ir pakvietimai
--   * komandos nariu tampa kūrėjas arba kūrėjo pakviestas ir sutikęs žmogus;
--   * kviečia kūrėjas, atsako pakviestasis (status, responded_at);
--   * nario rolę nustato duomenų bazė;
--   * narystei pasibaigus pakvietimas uždaromas — grįžtama su nauju.
-- Esami nariai ir pakvietimai nekeičiami.
-- =============================================================================
BEGIN;

-- -----------------------------------------------------------------------------
-- 1. Pakvietimai
-- -----------------------------------------------------------------------------
DROP POLICY IF EXISTS "send_team_invitations" ON public.team_invitations;
CREATE POLICY "send_team_invitations" ON public.team_invitations
  FOR INSERT TO authenticated
  WITH CHECK (
    invited_by = auth.uid()
    AND status = 'pending'
    AND EXISTS (SELECT 1 FROM public.teams t
                WHERE t.id = team_invitations.team_id AND t.creator_id = auth.uid())
  );

DROP POLICY IF EXISTS "respond_team_invitations" ON public.team_invitations;
CREATE POLICY "respond_team_invitations" ON public.team_invitations
  FOR UPDATE TO authenticated
  USING (invited_user_id = auth.uid() AND status = 'pending')
  WITH CHECK (invited_user_id = auth.uid() AND status IN ('accepted', 'declined'));

REVOKE INSERT, UPDATE ON public.team_invitations FROM anon, authenticated;
GRANT INSERT (team_id, invited_user_id, invited_by, status)
  ON public.team_invitations TO authenticated;
GRANT UPDATE (status, responded_at) ON public.team_invitations TO authenticated;

-- -----------------------------------------------------------------------------
-- 2. Nariai
-- -----------------------------------------------------------------------------
DROP POLICY IF EXISTS "user_join_team" ON public.team_members;
CREATE POLICY "user_join_team" ON public.team_members
  FOR INSERT TO authenticated
  WITH CHECK (
    user_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.teams t
      WHERE t.id = team_members.team_id
        AND (t.creator_id = auth.uid()
             OR EXISTS (SELECT 1 FROM public.team_invitations i
                        WHERE i.team_id = t.id
                          AND i.invited_user_id = auth.uid()
                          AND i.invited_by = t.creator_id
                          AND i.status = 'accepted'))
    )
  );

-- role lieka tarp leidžiamų stulpelių, nes programa jį siunčia; reikšmę nustato trigeris.
REVOKE INSERT, UPDATE ON public.team_members FROM anon, authenticated;
GRANT INSERT (team_id, user_id, role) ON public.team_members TO authenticated;

CREATE OR REPLACE FUNCTION public.qort_set_team_member_role()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF public.qort_is_client_call() THEN
    NEW.role := CASE WHEN EXISTS (SELECT 1 FROM public.teams t
                                  WHERE t.id = NEW.team_id AND t.creator_id = NEW.user_id)
                     THEN 'creator' ELSE 'member' END;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_qort_set_team_member_role ON public.team_members;
CREATE TRIGGER trg_qort_set_team_member_role
  BEFORE INSERT ON public.team_members
  FOR EACH ROW EXECUTE FUNCTION public.qort_set_team_member_role();

-- -----------------------------------------------------------------------------
-- 3. Narystės pabaiga (pašalino kūrėjas arba išėjo pats)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_close_team_invitations()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE public.team_invitations
  SET status = 'cancelled'
  WHERE team_id = OLD.team_id
    AND invited_user_id = OLD.user_id
    AND status IN ('pending', 'accepted');
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.qort_close_team_invitations() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_qort_close_team_invitations ON public.team_members;
CREATE TRIGGER trg_qort_close_team_invitations
  AFTER DELETE ON public.team_members
  FOR EACH ROW EXECUTE FUNCTION public.qort_close_team_invitations();

COMMIT;
