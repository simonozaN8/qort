-- =============================================================================
-- Saugumas: turnyrus ir renginius kuria tik super admino leidimą gavę vartotojai.
--
-- Spraga: events / tournaments INSERT buvo leidžiamas bet kuriam prisijungusiam
-- (owner_id = auth.uid()), o renginio savininkas UPDATE'u galėjo pats nustatyti
-- approval_status = 'approved' ir payment_status = 'confirmed'.
--
-- Sprendimas:
--   1. organizer_permissions — kas gali organizuoti. Rašo tik super admin per
--      set_organizer_permission(); vartotojas mato tik savo įrašą.
--   2. INSERT į events / tournaments — tik adminui arba teisę turinčiam savininkui.
--   3. Trigeriai: tvirtinimo, apmokėjimo, savininko ir RP fondo laukų ne adminas
--      nenustato. Teisę turintis organizatorius skelbia per publish_event() —
--      iškart, be tvirtinimo; admino atmestą renginį jis tik teikia peržiūrai.
--   4. Teisę atėmus: vykstantį turnyrą savininkas gali užbaigti (tournaments
--      UPDATE, mačai, events.status), bet naujų nekuria, neskelbia ir renginio
--      neredaguoja (redagavimas programėlėje perkuria turnyrus iš naujo).
-- =============================================================================

-- 1. Teisės ------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.organizer_permissions (
  user_id uuid PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  granted_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  granted_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.organizer_permissions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.organizer_permissions FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.organizer_permissions TO authenticated;

DROP POLICY IF EXISTS organizer_permissions_select ON public.organizer_permissions;
CREATE POLICY organizer_permissions_select ON public.organizer_permissions
  FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.qort_caller_is_super_admin());

CREATE OR REPLACE FUNCTION public.qort_caller_can_organize()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT auth.uid() IS NOT NULL AND (
    public.qort_caller_is_admin()
    OR EXISTS (SELECT 1 FROM public.organizer_permissions o
               WHERE o.user_id = auth.uid())
  );
$$;

CREATE OR REPLACE FUNCTION public.set_organizer_permission(
  p_user_id uuid,
  p_allowed boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.qort_caller_is_super_admin() THEN
    RAISE EXCEPTION 'Organizatoriaus teisę suteikia tik super adminas'
      USING ERRCODE = '42501';
  END IF;
  IF p_user_id IS NULL OR p_allowed IS NULL THEN
    RAISE EXCEPTION 'Trūksta duomenų' USING ERRCODE = '22023';
  END IF;

  IF p_allowed THEN
    INSERT INTO public.organizer_permissions (user_id, granted_by)
    VALUES (p_user_id, auth.uid())
    ON CONFLICT (user_id) DO NOTHING;
  ELSE
    DELETE FROM public.organizer_permissions WHERE user_id = p_user_id;
  END IF;
END;
$$;

-- Super admino sąrašas: be paieškos — turintys teisę, su paieška — visi atitinkantys.
CREATE OR REPLACE FUNCTION public.list_organizer_candidates(p_query text DEFAULT NULL)
RETURNS TABLE (user_id uuid, display_name text, nickname text,
               can_organize boolean, granted_at timestamptz)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_q text := NULLIF(btrim(p_query), '');
BEGIN
  IF NOT public.qort_caller_is_super_admin() THEN
    RAISE EXCEPTION 'Tik super adminui' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT p.id,
         btrim(concat_ws(' ', p.name, p.surname)),
         p.nickname::text,
         o.user_id IS NOT NULL,
         o.granted_at
  FROM public.profiles p
  LEFT JOIN public.organizer_permissions o ON o.user_id = p.id
  WHERE CASE WHEN v_q IS NULL THEN o.user_id IS NOT NULL
             ELSE COALESCE(p.is_test_bot, false) = false
              AND strpos(lower(concat_ws(' ', p.name, p.surname, p.nickname)), lower(v_q)) > 0
        END
  ORDER BY (o.user_id IS NOT NULL) DESC, 2, 3
  LIMIT 50;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.qort_caller_can_organize() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.set_organizer_permission(uuid, boolean) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.list_organizer_candidates(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qort_caller_can_organize() TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_organizer_permission(uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_organizer_candidates(text) TO authenticated;

-- 2. Politikos ---------------------------------------------------------------
DROP POLICY IF EXISTS events_insert_owner ON public.events;
CREATE POLICY events_insert_owner ON public.events
  FOR INSERT TO authenticated
  WITH CHECK (
    public.qort_caller_is_admin()
    OR (owner_id = auth.uid() AND public.qort_caller_can_organize())
  );

-- Dubliuotos politikos: "Owner manage tournaments" (ALL) leistų INSERT be teisės.
-- SELECT / UPDATE / DELETE savininkui lieka per tournaments_select_visible,
-- tournaments_update_owner, tournaments_delete_owner.
DROP POLICY IF EXISTS "Authenticated users can create tournaments" ON public.tournaments;
DROP POLICY IF EXISTS "Owner manage tournaments" ON public.tournaments;
DROP POLICY IF EXISTS "Owners can delete their tournaments" ON public.tournaments;
DROP POLICY IF EXISTS "Owners can update their tournaments" ON public.tournaments;
DROP POLICY IF EXISTS tournaments_insert_owner ON public.tournaments;
CREATE POLICY tournaments_insert_owner ON public.tournaments
  FOR INSERT TO authenticated
  WITH CHECK (
    public.qort_caller_is_admin()
    OR (owner_id = auth.uid()
        AND public.qort_caller_can_organize()
        AND (event_id IS NULL
             OR EXISTS (SELECT 1 FROM public.events e
                        WHERE e.id = tournaments.event_id AND e.owner_id = auth.uid())))
  );

-- 3. Trigeriai ---------------------------------------------------------------
-- Ne SECURITY DEFINER: qort_is_client_call() turi matyti tikrąjį current_user.
CREATE OR REPLACE FUNCTION public.qort_guard_event()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NOT public.qort_is_client_call() OR public.qort_caller_is_admin() THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF COALESCE(NEW.approval_status, '') <> 'pending' THEN
      NEW.approval_status := 'draft';
    END IF;
    -- „Apmokėta“ — tik su galiojančiu partnerio kodu; kitaip patvirtina adminas.
    NEW.payment_status := CASE WHEN EXISTS (
        SELECT 1 FROM public.partner_codes c
        WHERE c.code = upper(btrim(NEW.partner_code_used))
          AND c.is_active = true
          AND (COALESCE(c.sport, '') = '' OR c.sport = NEW.sport)
      ) THEN 'confirmed' ELSE 'unpaid' END;
    NEW.organizer_service_fee := 49;
    NEW.admin_review_note := NULL;
    NEW.reviewed_at := NULL;
    NEW.reviewed_by := NULL;
    RETURN NEW;
  END IF;

  IF NOT public.qort_caller_can_organize()
     AND (to_jsonb(NEW) - 'status') IS DISTINCT FROM (to_jsonb(OLD) - 'status') THEN
    RAISE EXCEPTION 'Neturite organizatoriaus teisės — renginio redaguoti negalima'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.approval_status IS DISTINCT FROM OLD.approval_status
     AND NOT (NEW.approval_status = 'pending'
              AND COALESCE(OLD.approval_status, 'draft') IN ('draft', 'rejected')) THEN
    RAISE EXCEPTION 'Renginio tvirtinimo būseną keičia tik administratorius'
      USING ERRCODE = '42501';
  END IF;
  IF NEW.payment_status IS DISTINCT FROM OLD.payment_status THEN
    RAISE EXCEPTION 'Mokėjimo būseną keičia tik administratorius'
      USING ERRCODE = '42501';
  END IF;

  NEW.owner_id := OLD.owner_id;
  NEW.organizer_service_fee := OLD.organizer_service_fee;
  NEW.partner_code_used := OLD.partner_code_used;
  NEW.admin_review_note := OLD.admin_review_note;
  NEW.reviewed_at := OLD.reviewed_at;
  NEW.reviewed_by := OLD.reviewed_by;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS qort_guard_event ON public.events;
CREATE TRIGGER qort_guard_event
  BEFORE INSERT OR UPDATE ON public.events
  FOR EACH ROW EXECUTE FUNCTION public.qort_guard_event();

-- RP fondas: finalize_tournament_results pasitiki rp_value, kai renginys
-- patvirtintas. Kadangi organizatorius skelbia pats, savo fondo jis nenustato:
-- 0 = dinaminis (dalyviai x 10).
CREATE OR REPLACE FUNCTION public.qort_guard_tournament()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NOT public.qort_is_client_call() OR public.qort_caller_is_admin() THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.rp_value := 0;
  ELSE
    NEW.rp_value := OLD.rp_value;
    NEW.owner_id := OLD.owner_id;
    NEW.event_id := OLD.event_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS qort_guard_tournament ON public.tournaments;
CREATE TRIGGER qort_guard_tournament
  BEFORE INSERT OR UPDATE ON public.tournaments
  FOR EACH ROW EXECUTE FUNCTION public.qort_guard_tournament();

-- 4. Skelbimas ---------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.publish_event(p_event_id uuid)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_event public.events%ROWTYPE;
BEGIN
  SELECT * INTO v_event FROM public.events WHERE id = p_event_id FOR UPDATE;
  IF NOT FOUND OR v_event.owner_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'Skelbti gali tik renginio savininkas' USING ERRCODE = '42501';
  END IF;
  IF NOT public.qort_caller_can_organize() THEN
    RAISE EXCEPTION 'Neturite organizatoriaus teisės' USING ERRCODE = '42501';
  END IF;

  IF v_event.approval_status IN ('approved', 'pending') THEN
    RETURN v_event.approval_status;
  END IF;

  -- Admino atmestas renginys grįžta peržiūrai, o ne skelbiamas iškart.
  IF v_event.approval_status = 'rejected' THEN
    UPDATE public.events
    SET approval_status = 'pending', rejection_reason = NULL
    WHERE id = p_event_id;
    RETURN 'pending';
  END IF;

  UPDATE public.events
  SET approval_status = 'approved', status = 'open', rejection_reason = NULL
  WHERE id = p_event_id;
  UPDATE public.tournaments
  SET status = 'open'
  WHERE event_id = p_event_id AND status = 'draft';
  RETURN 'approved';
END;
$$;

REVOKE EXECUTE ON FUNCTION public.publish_event(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.publish_event(uuid) TO authenticated;
