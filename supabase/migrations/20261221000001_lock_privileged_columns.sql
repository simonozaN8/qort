-- =============================================================================
-- Saugumas (A dalis): kliento tiesioginiai įrašai nebegali keisti taškų,
-- administratoriaus teisių ir turnyrų rezultatų stulpelių.
--
-- Iki šiol RLS leido vartotojui UPDATE savo `profiles` eilutę be apribojimų,
-- t. y. ir `is_super_admin`, `is_admin`, `role`, `xp`, `blitz_points`;
-- `user_sports` — savo `official_rp`; `tournament_participants` — savo
-- `final_place` / `earned_rp`.
--
-- Principas: trigeriai tikrina `current_user`. Kai įrašas ateina tiesiai iš
-- kliento (PostgREST), current_user = 'authenticated' arba 'anon'. Kai jis
-- daromas SECURITY DEFINER funkcijos viduje (award_points ir pan.) arba per
-- service_role, current_user yra funkcijos savininkas / service_role, todėl
-- serverio logika veikia kaip anksčiau.
--
-- Suderinama su dabartiniu klientu: draudžiami pakeitimai tyliai atstatomi
-- (ne klaida), kad senos programėlės versijos neužlūžtų.
-- =============================================================================

CREATE OR REPLACE FUNCTION public.qort_is_client_call()
RETURNS boolean
LANGUAGE sql
STABLE
AS $$
  SELECT current_user IN ('authenticated', 'anon');
$$;

CREATE OR REPLACE FUNCTION public.qort_caller_is_super_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    (SELECT p.is_super_admin = true FROM public.profiles p WHERE p.id = auth.uid()),
    false
  );
$$;

REVOKE EXECUTE ON FUNCTION public.qort_caller_is_super_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qort_caller_is_super_admin() TO authenticated;

-- Ar kvietėjas valdo turnyrą (savininkas / platformos admin / super admin).
-- Nenaudojame can_manage_tournament(): produkcijoje ji lūžta, nes egzistuoja
-- dvi is_tournament_owner() versijos (uuid) ir (uuid, uuid DEFAULT ...).
CREATE OR REPLACE FUNCTION public.qort_caller_manages_tournament(p_tournament_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.is_platform_admin()
      OR public.qort_caller_is_super_admin()
      OR EXISTS (
        SELECT 1 FROM public.tournaments t
        WHERE t.id = p_tournament_id AND t.owner_id = auth.uid()
      );
$$;

REVOKE EXECUTE ON FUNCTION public.qort_caller_manages_tournament(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qort_caller_manages_tournament(uuid) TO authenticated;

-- Pradinis RP pagal lygį (sutampa su sports_settings_content.dart _defaultRpForLevel).
CREATE OR REPLACE FUNCTION public.qort_level_default_rp(p_level integer)
RETURNS integer
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE p_level
    WHEN 1 THEN 800
    WHEN 2 THEN 1000
    WHEN 3 THEN 1200
    WHEN 4 THEN 1500
    WHEN 5 THEN 2000
    ELSE 1000
  END;
$$;

-- -----------------------------------------------------------------------------
-- profiles
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.protect_profile_columns()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NOT public.qort_is_client_call() OR public.qort_caller_is_super_admin() THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    NEW.is_super_admin := false;
    NEW.is_admin := false;
    NEW.role := 'user';
    NEW.xp := 0;
    NEW.total_xp := 0;
    NEW.blitz_points := 0;
    NEW.q_coins := 0;
    NEW.rp := 0;
    RETURN NEW;
  END IF;

  -- UPDATE: teisės ir taškai keičiami tik serveryje
  NEW.is_super_admin := OLD.is_super_admin;
  NEW.is_admin := OLD.is_admin;
  NEW.role := OLD.role;
  NEW.xp := OLD.xp;
  NEW.total_xp := OLD.total_xp;
  NEW.blitz_points := OLD.blitz_points;
  NEW.q_coins := OLD.q_coins;
  NEW.rp := OLD.rp;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS protect_profile_columns ON public.profiles;
CREATE TRIGGER protect_profile_columns
  BEFORE INSERT OR UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.protect_profile_columns();

-- Politika leido įterpti profilį su bet kokiu id (WITH CHECK true).
-- Lieka `profiles_insert_own` ir "Users can insert their own profile." (id = auth.uid()).
DROP POLICY IF EXISTS "Insert own profile" ON public.profiles;

-- -----------------------------------------------------------------------------
-- user_sports
-- -----------------------------------------------------------------------------
-- Klientas gali:
--   * sukurti sportą su RP 0 arba pradiniu RP pagal lygį;
--   * keisti RP tik kol sporte dar nėra uždirbto RP istorijos
--     (pradinis savęs įvertinimas), ir tik į 0 arba pradinį RP pagal lygį.
-- Visa kita (rp_history, mačų skaičiai, uždirbtas RP) — tik serveris.
CREATE OR REPLACE FUNCTION public.protect_user_sports_columns()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_default integer;
BEGIN
  IF NOT public.qort_is_client_call() OR public.qort_caller_is_super_admin() THEN
    RETURN NEW;
  END IF;

  v_default := public.qort_level_default_rp(NEW.level);

  IF TG_OP = 'INSERT' THEN
    IF COALESCE(NEW.official_rp, 0) NOT IN (0, v_default) THEN
      NEW.official_rp := v_default;
    END IF;
    NEW.global_score := NEW.official_rp;
    NEW.rp_history := '[]'::jsonb;
    NEW.matches_won := 0;
    NEW.matches_lost := 0;
    RETURN NEW;
  END IF;

  NEW.rp_history := OLD.rp_history;
  NEW.matches_won := OLD.matches_won;
  NEW.matches_lost := OLD.matches_lost;

  IF NEW.official_rp IS DISTINCT FROM OLD.official_rp THEN
    IF jsonb_array_length(COALESCE(OLD.rp_history, '[]'::jsonb)) = 0
       AND COALESCE(NEW.official_rp, 0) IN (0, v_default) THEN
      NULL; -- leidžiamas pradinis įvertinimas
    ELSE
      NEW.official_rp := OLD.official_rp;
    END IF;
  END IF;
  NEW.global_score := NEW.official_rp;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS protect_user_sports_columns ON public.user_sports;
CREATE TRIGGER protect_user_sports_columns
  BEFORE INSERT OR UPDATE ON public.user_sports
  FOR EACH ROW EXECUTE FUNCTION public.protect_user_sports_columns();

-- -----------------------------------------------------------------------------
-- tournament_participants
-- -----------------------------------------------------------------------------
-- final_place / earned_rp / earned_xp gali keisti tik turnyro valdytojas
-- (savininkas, platformos administratorius, super admin) arba serveris.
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
    RETURN NEW;
  END IF;

  NEW.final_place := OLD.final_place;
  NEW.earned_rp := OLD.earned_rp;
  NEW.earned_xp := OLD.earned_xp;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS protect_participant_results ON public.tournament_participants;
CREATE TRIGGER protect_participant_results
  BEFORE INSERT OR UPDATE ON public.tournament_participants
  FOR EACH ROW EXECUTE FUNCTION public.protect_participant_results();
