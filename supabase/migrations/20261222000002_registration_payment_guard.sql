-- =============================================================================
-- Saugumas (D dalis): turnyro registracija ir mokėjimai.
--
-- Kas buvo produkcijoje (2026-12-21, patvirtinta atšaukiamose transakcijose):
--   * Dalyvis galėjo tiesiogiai atnaujinti savo tournament_participants
--     eilutę (politika tp_update_manager: user_id = auth.uid()) ir pasižymėti
--     payment_status = 'paid', pakeisti status, tournament_id ir pan.
--   * register_for_tournament skirdavo +25 XP už kiekvieną registraciją be
--     patikros, ar už tą turnyrą XP jau gautas. Kadangi savo registraciją
--     galima ištrinti, o turnyrų susikurti — kiek nori, XP buvo galima rinkti
--     be galo (susikurti turnyrą, registruotis / išsiregistruoti ratu).
--   * Registruotis buvo galima ir į 'draft' (nepatvirtintus) turnyrus.
--   * Abi funkcijos be SET search_path, EXECUTE turėjo PUBLIC/anon.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. tournament_participants: dalyvis nebegali keisti mokėjimo / statuso /
--    priklausymo laukų. Išplečiamas A dalies trigeris.
-- -----------------------------------------------------------------------------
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
    RETURN NEW;
  END IF;

  -- UPDATE ne valdytojo: rezultatai, mokėjimas, statusas ir priklausymas
  -- turnyrui / vartotojui keičiami tik valdytojo arba serverio.
  NEW.final_place := OLD.final_place;
  NEW.earned_rp := OLD.earned_rp;
  NEW.earned_xp := OLD.earned_xp;
  NEW.payment_status := OLD.payment_status;
  NEW.paid_at := OLD.paid_at;
  NEW.paid_by := OLD.paid_by;
  NEW.status := OLD.status;
  NEW.tournament_id := OLD.tournament_id;
  NEW.user_id := OLD.user_id;
  RETURN NEW;
END;
$$;

-- -----------------------------------------------------------------------------
-- 2. mark_payment_as_paid: ta pati logika + search_path, NULL saugus
--    savininko palyginimas, be anon.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.mark_payment_as_paid(
  p_participant_id uuid,
  p_payment_method text DEFAULT 'cash'::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_owner_id uuid;
  v_found boolean;
BEGIN
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_authenticated');
  END IF;

  SELECT true, t.owner_id
  INTO v_found, v_owner_id
  FROM public.tournament_participants tp
  JOIN public.tournaments t ON t.id = tp.tournament_id
  WHERE tp.id = p_participant_id;

  IF NOT COALESCE(v_found, false) THEN
    RETURN jsonb_build_object('success', false, 'error', 'participant_not_found');
  END IF;

  IF v_owner_id IS DISTINCT FROM v_user_id
     AND NOT EXISTS (
       SELECT 1 FROM public.profiles
       WHERE id = v_user_id AND is_super_admin = true
     ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_authorized');
  END IF;

  UPDATE public.tournament_participants
  SET payment_status = 'paid', paid_at = NOW(), paid_by = v_user_id
  WHERE id = p_participant_id;

  RETURN jsonb_build_object('success', true, 'payment_status', 'paid', 'method', p_payment_method);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.mark_payment_as_paid(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_payment_as_paid(uuid, text) TO authenticated;

-- -----------------------------------------------------------------------------
-- 3. register_for_tournament: be 'draft'; XP tik 1 kartą turnyrui, ne už savo
--    turnyrą, ne daugiau 5 per dieną. Kita logika nepakeista.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.register_for_tournament(
  p_tournament_id uuid,
  p_team_name text DEFAULT NULL::text,
  p_division text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_tournament RECORD;
  v_current_count integer;
  v_user_rp integer;
  v_user_xp integer;
  v_payment_status text;
  v_participant_id uuid;
  v_xp_awarded integer := 0;
BEGIN
  v_user_id := auth.uid();
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_authenticated');
  END IF;

  SELECT * INTO v_tournament
  FROM public.tournaments
  WHERE id = p_tournament_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'tournament_not_found');
  END IF;

  -- 'draft' = renginys dar nepatvirtintas (patvirtinus tampa 'open')
  IF v_tournament.status NOT IN ('registration', 'ready', 'open') THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'registration_closed',
      'status', v_tournament.status
    );
  END IF;

  IF v_tournament.start_date IS NOT NULL
     AND v_tournament.start_date < NOW() THEN
    RETURN jsonb_build_object('success', false, 'error', 'deadline_passed');
  END IF;

  SELECT COUNT(*) INTO v_current_count
  FROM public.tournament_participants
  WHERE tournament_id = p_tournament_id;

  IF COALESCE(v_tournament.is_unlimited_participants, FALSE) = FALSE
     AND v_tournament.max_participants IS NOT NULL
     AND v_current_count >= v_tournament.max_participants THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'tournament_full',
      'current', v_current_count,
      'max', v_tournament.max_participants
    );
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.tournament_participants
    WHERE tournament_id = p_tournament_id AND user_id = v_user_id
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'already_registered');
  END IF;

  IF v_tournament.min_rp IS NOT NULL OR v_tournament.max_rp IS NOT NULL THEN
    SELECT official_rp INTO v_user_rp
    FROM public.user_sports
    WHERE user_id = v_user_id AND sport = v_tournament.sport;

    IF v_user_rp IS NULL THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'sport_not_registered',
        'sport', v_tournament.sport
      );
    END IF;

    IF v_tournament.min_rp IS NOT NULL AND v_user_rp < v_tournament.min_rp THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'rp_too_low',
        'user_rp', v_user_rp,
        'required_min', v_tournament.min_rp
      );
    END IF;

    IF v_tournament.max_rp IS NOT NULL AND v_user_rp > v_tournament.max_rp THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'rp_too_high',
        'user_rp', v_user_rp,
        'required_max', v_tournament.max_rp
      );
    END IF;
  END IF;

  IF v_tournament.min_xp IS NOT NULL AND v_tournament.min_xp > 0 THEN
    SELECT xp INTO v_user_xp FROM public.profiles WHERE id = v_user_id;
    IF COALESCE(v_user_xp, 0) < v_tournament.min_xp THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'xp_too_low',
        'user_xp', COALESCE(v_user_xp, 0),
        'required_min', v_tournament.min_xp
      );
    END IF;
  END IF;

  IF v_tournament.entry_fee IS NOT NULL AND v_tournament.entry_fee > 0 THEN
    v_payment_status := 'unpaid';
  ELSE
    v_payment_status := 'not_required';
  END IF;

  INSERT INTO public.tournament_participants (
    tournament_id, user_id, team_name, division,
    payment_status, status, created_at
  ) VALUES (
    p_tournament_id, v_user_id, p_team_name, p_division,
    v_payment_status, 'confirmed', NOW()
  )
  RETURNING id INTO v_participant_id;

  -- XP: tik ne už savo turnyrą, 1 kartą turnyrui (net jei išsiregistravo
  -- ir vėl užsiregistravo), ne daugiau 5 per dieną.
  IF v_tournament.owner_id IS DISTINCT FROM v_user_id
     AND NOT public.qort_ledger_has(v_user_id, 'tournament_registered', p_tournament_id)
     AND public.qort_ledger_count_today(v_user_id, 'tournament_registered') < 5 THEN
    PERFORM public.award_points(
      v_user_id, 'xp', 25,
      'tournament_registered',
      'Užregistruotas: ' || COALESCE(v_tournament.name, 'Turnyras'),
      p_tournament_id, 'tournament_participant',
      jsonb_build_object('tournament_id', p_tournament_id)
    );
    v_xp_awarded := 25;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'participant_id', v_participant_id,
    'payment_status', v_payment_status,
    'entry_fee', v_tournament.entry_fee,
    'needs_payment', v_payment_status = 'unpaid',
    'tournament_name', v_tournament.name,
    'xp_awarded', v_xp_awarded
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.register_for_tournament(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_for_tournament(uuid, text, text) TO authenticated;
