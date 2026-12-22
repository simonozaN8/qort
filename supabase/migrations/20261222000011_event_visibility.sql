-- =============================================================================
-- Renginių matomumas:
--   1. Privatų renginį mato savininkas, adminai, jo dalyviai ir tie, kas
--      atidarė pakvietimo nuorodą (/event/<id>). Turnyrų taisyklė remiasi
--      events RLS, todėl jie slepiami kartu.
--   2. Sraute nerodomi nepaskelbtų ir nematomų renginių įrašai.
--   3. Kainos, rėmėjai ir pokalbis matomi tik matant patį renginį / turnyrą:
--      kitaip iš jų būtų galima sužinoti privataus renginio id.
--   4. Į privatų turnyrą be pakvietimo neužsiregistruojama.
-- =============================================================================

-- 1. ------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.event_access (
  event_id uuid NOT NULL REFERENCES public.events(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (event_id, user_id)
);
-- Klientams neprieinama: įrašo tik open_event_link(), skaito tik funkcijos.
ALTER TABLE public.event_access ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.event_access FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.qort_caller_invited(p_event_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (SELECT 1 FROM public.event_access a
                 WHERE a.event_id = p_event_id AND a.user_id = auth.uid())
      OR EXISTS (SELECT 1 FROM public.tournaments t
                 JOIN public.tournament_participants p ON p.tournament_id = t.id
                 WHERE t.event_id = p_event_id AND p.user_id = auth.uid());
$$;
REVOKE EXECUTE ON FUNCTION public.qort_caller_invited(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qort_caller_invited(uuid) TO authenticated;

-- Savininko ir super admino taisyklės lieka atskiros.
DROP POLICY IF EXISTS anyone_read_approved_events ON public.events;
CREATE POLICY anyone_read_approved_events ON public.events
  FOR SELECT TO authenticated
  USING (approval_status = 'approved'
         AND (is_private IS NOT TRUE
              OR public.qort_caller_is_admin()
              OR public.qort_caller_invited(id)));

-- Atidaro nuorodą: paskelbtą privatų renginį nuo šiol mato ir kviečiantysis.
-- Grąžina, ar renginys kviečiančiajam matomas.
CREATE OR REPLACE FUNCTION public.open_event_link(p_event_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_event public.events%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RETURN false; END IF;
  SELECT * INTO v_event FROM public.events WHERE id = p_event_id;
  IF NOT FOUND THEN RETURN false; END IF;
  IF v_event.owner_id = auth.uid() OR public.qort_caller_is_super_admin() THEN
    RETURN true;
  END IF;
  IF v_event.approval_status IS DISTINCT FROM 'approved' THEN RETURN false; END IF;
  IF v_event.is_private THEN
    INSERT INTO public.event_access (event_id, user_id)
    VALUES (p_event_id, auth.uid()) ON CONFLICT DO NOTHING;
  END IF;
  RETURN true;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.open_event_link(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.open_event_link(uuid) TO authenticated;

-- 2. ------------------------------------------------------------------------
-- events užklausai galioja events RLS, todėl privatūs filtruojami savaime.
DROP POLICY IF EXISTS anyone_read_feed ON public.feed_posts;
CREATE POLICY anyone_read_feed ON public.feed_posts
  FOR SELECT TO authenticated
  USING (event_id IS NULL
         OR EXISTS (SELECT 1 FROM public.events e
                    WHERE e.id = feed_posts.event_id
                      AND e.approval_status = 'approved'));

-- Ištrynus renginį įrašo event_id tampa NULL, ir jis taptų viešas.
CREATE OR REPLACE FUNCTION public.qort_drop_hidden_event_feed()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF OLD.is_private OR OLD.approval_status IS DISTINCT FROM 'approved' THEN
    DELETE FROM public.feed_posts WHERE event_id = OLD.id;
  END IF;
  RETURN OLD;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.qort_drop_hidden_event_feed() FROM PUBLIC, anon, authenticated;

-- „zz“: po qort_guard_event_delete, kuris gali trynimą atmesti.
DROP TRIGGER IF EXISTS zz_drop_hidden_event_feed ON public.events;
CREATE TRIGGER zz_drop_hidden_event_feed
  BEFORE DELETE ON public.events
  FOR EACH ROW EXECUTE FUNCTION public.qort_drop_hidden_event_feed();

-- 3. ------------------------------------------------------------------------
DROP POLICY IF EXISTS anyone_read_tiers ON public.pricing_tiers;
CREATE POLICY anyone_read_tiers ON public.pricing_tiers
  FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.events e WHERE e.id = pricing_tiers.event_id));

DROP POLICY IF EXISTS anyone_read_sponsors ON public.event_sponsors;
CREATE POLICY anyone_read_sponsors ON public.event_sponsors
  FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.events e WHERE e.id = event_sponsors.event_id));

DROP POLICY IF EXISTS "Visi mato chatą" ON public.tournament_chat;
DROP POLICY IF EXISTS tchat_select_authenticated ON public.tournament_chat;
CREATE POLICY tchat_select_authenticated ON public.tournament_chat
  FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tournaments t WHERE t.id = tournament_chat.tournament_id));

-- 4. ------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_guard_private_join()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_event uuid;
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  SELECT e.id INTO v_event
  FROM public.tournaments t JOIN public.events e ON e.id = t.event_id
  WHERE t.id = NEW.tournament_id AND e.is_private;
  IF v_event IS NOT NULL
     AND NOT public.qort_caller_invited(v_event)
     AND NOT public.qort_caller_manages_tournament(NEW.tournament_id) THEN
    RAISE EXCEPTION 'Privatus turnyras — registruotis galima tik su pakvietimo nuoroda'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.qort_guard_private_join() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS qort_guard_private_join ON public.tournament_participants;
CREATE TRIGGER qort_guard_private_join
  BEFORE INSERT ON public.tournament_participants
  FOR EACH ROW EXECUTE FUNCTION public.qort_guard_private_join();
