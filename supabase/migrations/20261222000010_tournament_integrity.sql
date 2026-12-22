-- =============================================================================
-- Turnyro duomenų vientisumas:
--   1. Piramidė: laimėjęs iššūkį užima pralaimėjusiojo vietą (apsikeičia).
--   2. Piramidės vietos, rankinės eilės ir traumos žymos dalyvis pats nekeičia.
--   3. Iš prasidėjusio ar baigto turnyro dalyvis pats neišsitrina.
--   4. Organizatorius neištrina turnyro su dalyviais ar mačais (FK palieka juos
--      be turnyro) — tokį turnyrą reikia atšaukti: cancel_tournament().
--   5. award_tournament_medal() klientai nebekviečia: ji be teisių patikros.
-- =============================================================================

-- 1. ------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_apply_ladder_result()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_winner integer;
  v_loser integer;
  v_loser_id uuid;
BEGIN
  IF OLD.status = 'completed' AND OLD.winner_id IS NOT DISTINCT FROM NEW.winner_id THEN
    RETURN NEW;
  END IF;
  IF NEW.winner_id = NEW.player1_id THEN
    v_loser_id := NEW.player2_id;
  ELSIF NEW.winner_id = NEW.player2_id THEN
    v_loser_id := NEW.player1_id;
  ELSE
    RETURN NEW;
  END IF;

  -- Vienu metu baigti mačai to paties turnyro vietas keičia paeiliui.
  PERFORM 1 FROM public.tournament_participants
  WHERE tournament_id = NEW.tournament_id AND ladder_position IS NOT NULL
  ORDER BY id FOR UPDATE;

  SELECT ladder_position INTO v_winner FROM public.tournament_participants
  WHERE tournament_id = NEW.tournament_id AND user_id = NEW.winner_id;
  SELECT ladder_position INTO v_loser FROM public.tournament_participants
  WHERE tournament_id = NEW.tournament_id AND user_id = v_loser_id;

  -- Mažesnis skaičius — aukščiau. Aukščiau stovinčiojo pergalė nieko nekeičia.
  IF v_winner > v_loser THEN
    UPDATE public.tournament_participants
    SET ladder_position = CASE WHEN user_id = NEW.winner_id THEN v_loser ELSE v_winner END
    WHERE tournament_id = NEW.tournament_id
      AND user_id IN (NEW.winner_id, v_loser_id);
  END IF;
  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.qort_apply_ladder_result() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS qort_apply_ladder_result ON public.matches;
CREATE TRIGGER qort_apply_ladder_result
  AFTER UPDATE ON public.matches
  FOR EACH ROW
  WHEN (NEW.stage = 'ladder' AND NEW.status = 'completed'
        AND NEW.tournament_id IS NOT NULL AND NEW.winner_id IS NOT NULL)
  EXECUTE FUNCTION public.qort_apply_ladder_result();

-- 2. ------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.protect_participant_results()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NOT public.qort_is_client_call()
     OR public.qort_caller_manages_tournament(NEW.tournament_id) THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    NEW.final_place := NULL;
    NEW.earned_rp := 0;
    NEW.earned_xp := 0;
    NEW.payment_status := NULL;
    NEW.paid_at := NULL;
    NEW.paid_by := NULL;
    NEW.ladder_position := NULL;
    NEW.manual_rank := NULL;
    NEW.is_injured := false;
    RETURN NEW;
  END IF;

  -- UPDATE ne valdytojo: rezultatai, mokėjimas, statusas, vieta piramidėje ir
  -- priklausymas turnyrui / vartotojui keičiami tik valdytojo arba serverio.
  NEW.final_place := OLD.final_place;
  NEW.earned_rp := OLD.earned_rp;
  NEW.earned_xp := OLD.earned_xp;
  NEW.payment_status := OLD.payment_status;
  NEW.paid_at := OLD.paid_at;
  NEW.paid_by := OLD.paid_by;
  NEW.status := OLD.status;
  NEW.tournament_id := OLD.tournament_id;
  NEW.user_id := OLD.user_id;
  NEW.ladder_position := OLD.ladder_position;
  NEW.manual_rank := OLD.manual_rank;
  NEW.is_injured := OLD.is_injured;
  RETURN NEW;
END;
$$;

-- 3. ------------------------------------------------------------------------
-- SECURITY DEFINER: RLS gali slėpti turnyrą nuo dalyvio.
CREATE OR REPLACE FUNCTION public.qort_tournament_is_closed(p_tournament_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (SELECT 1 FROM public.tournaments t
                 WHERE t.id = p_tournament_id
                   AND (t.finished_at IS NOT NULL
                        OR t.status IN ('finished', 'cancelled', 'archived')));
$$;
REVOKE EXECUTE ON FUNCTION public.qort_tournament_is_closed(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qort_tournament_is_closed(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.qort_guard_participant_delete()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NOT public.qort_is_client_call()
     OR OLD.tournament_id IS NULL
     OR public.qort_caller_is_admin() THEN
    RETURN OLD;
  END IF;
  IF public.qort_tournament_is_closed(OLD.tournament_id) THEN
    RAISE EXCEPTION 'Turnyras baigtas — dalyvių sąrašas nebekeičiamas'
      USING ERRCODE = '42501';
  END IF;
  IF EXISTS (SELECT 1 FROM public.matches m
             WHERE m.tournament_id = OLD.tournament_id
               AND OLD.user_id IN (m.player1_id, m.player2_id)) THEN
    RAISE EXCEPTION 'Turnyras jau prasidėjo — dalyvio pašalinti nebegalima'
      USING ERRCODE = '42501';
  END IF;
  RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS qort_guard_participant_delete ON public.tournament_participants;
CREATE TRIGGER qort_guard_participant_delete
  BEFORE DELETE ON public.tournament_participants
  FOR EACH ROW EXECUTE FUNCTION public.qort_guard_participant_delete();

-- 4. ------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_guard_tournament_delete()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF public.qort_is_client_call()
     AND NOT public.qort_caller_is_admin()
     AND (EXISTS (SELECT 1 FROM public.tournament_participants p WHERE p.tournament_id = OLD.id)
          OR EXISTS (SELECT 1 FROM public.matches m WHERE m.tournament_id = OLD.id)) THEN
    RAISE EXCEPTION 'Turnyre yra dalyvių ar mačų — jo ištrinti negalima, tik atšaukti'
      USING ERRCODE = '42501';
  END IF;
  RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS qort_guard_tournament_delete ON public.tournaments;
CREATE TRIGGER qort_guard_tournament_delete
  BEFORE DELETE ON public.tournaments
  FOR EACH ROW EXECUTE FUNCTION public.qort_guard_tournament_delete();

-- Renginio trynimas kaskada pašalina turnyrus ne kliento vardu, todėl
-- tikrinama ir čia.
CREATE OR REPLACE FUNCTION public.qort_guard_event_delete()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF public.qort_is_client_call()
     AND NOT public.qort_caller_is_admin()
     AND EXISTS (SELECT 1 FROM public.tournaments t
                 WHERE t.event_id = OLD.id
                   AND (EXISTS (SELECT 1 FROM public.tournament_participants p WHERE p.tournament_id = t.id)
                        OR EXISTS (SELECT 1 FROM public.matches m WHERE m.tournament_id = t.id))) THEN
    RAISE EXCEPTION 'Renginyje yra dalyvių ar mačų — jo ištrinti negalima, tik atšaukti'
      USING ERRCODE = '42501';
  END IF;
  RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS qort_guard_event_delete ON public.events;
CREATE TRIGGER qort_guard_event_delete
  BEFORE DELETE ON public.events
  FOR EACH ROW EXECUTE FUNCTION public.qort_guard_event_delete();

-- 5. ------------------------------------------------------------------------
REVOKE EXECUTE ON FUNCTION public.award_tournament_medal(uuid, uuid, integer, text)
  FROM PUBLIC, anon, authenticated;
