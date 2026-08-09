-- =============================================================================
-- Auto-award turnyro medalį kai final_place <= 3
-- =============================================================================

ALTER TABLE public.tournament_participants
  ADD COLUMN IF NOT EXISTS final_place INTEGER;

CREATE OR REPLACE FUNCTION public.on_tournament_finished()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tournament_name TEXT;
BEGIN
  IF NEW.user_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF NEW.final_place IS NOT NULL
     AND NEW.final_place <= 3
     AND (OLD.final_place IS DISTINCT FROM NEW.final_place) THEN

    SELECT name INTO v_tournament_name
    FROM public.tournaments
    WHERE id = NEW.tournament_id;

    PERFORM public.award_tournament_medal(
      NEW.user_id,
      NEW.tournament_id,
      NEW.final_place,
      v_tournament_name
    );
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trigger_tournament_medal ON public.tournament_participants;
CREATE TRIGGER trigger_tournament_medal
  AFTER INSERT OR UPDATE OF final_place ON public.tournament_participants
  FOR EACH ROW
  EXECUTE FUNCTION public.on_tournament_finished();
