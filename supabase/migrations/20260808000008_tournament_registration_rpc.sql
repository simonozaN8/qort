-- =============================================================================
-- Tournament registration RPC: UNIQUE + atomic register + mark payment
-- Pastaba: 20260808000007 jau užimtas (display_name) — šis failas 00008.
-- =============================================================================
-- Schema adaptacijos vs. pradinio draft'o:
--   statusai: open/draft/... (ne registration/ready)
--   savininkas: owner_id (ne host_id)
--   payment_status: pending / paid_cash / paid_online
--   registration_deadline: ant events (ne tournaments)
--   lygiai: divisions JSON (min_level/max_level)
-- =============================================================================

-- 0. Mokėjimo stulpeliai (jei trūksta)
ALTER TABLE public.tournament_participants
  ADD COLUMN IF NOT EXISTS paid_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS paid_by UUID REFERENCES public.profiles(id);

-- 1. UNIQUE (tournament_id, user_id) — nulis dvigubų registracijų
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'unique_tournament_participant'
  ) THEN
    DELETE FROM public.tournament_participants tp1
    WHERE tp1.user_id IS NOT NULL
      AND EXISTS (
        SELECT 1 FROM public.tournament_participants tp2
        WHERE tp2.tournament_id = tp1.tournament_id
          AND tp2.user_id = tp1.user_id
          AND tp2.id < tp1.id
      );

    ALTER TABLE public.tournament_participants
      ADD CONSTRAINT unique_tournament_participant
      UNIQUE (tournament_id, user_id);
  END IF;
END $$;

-- 2. RPC: atominė registracija
CREATE OR REPLACE FUNCTION public.register_for_tournament(
  p_tournament_id UUID,
  p_team_name TEXT DEFAULT NULL,
  p_division TEXT DEFAULT NULL,
  p_team_id UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id UUID;
  v_tournament RECORD;
  v_event RECORD;
  v_current_count INTEGER;
  v_user_level INTEGER;
  v_user_rp INTEGER;
  v_payment_status TEXT;
  v_participant_id UUID;
  v_min_level INTEGER;
  v_max_level INTEGER;
  v_div JSONB;
  v_display_name TEXT;
BEGIN
  v_user_id := auth.uid();
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_authenticated');
  END IF;

  -- Lock turnyro eilutės (capacity race)
  SELECT * INTO v_tournament
  FROM public.tournaments
  WHERE id = p_tournament_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'tournament_not_found');
  END IF;

  -- Vieša registracija tik kai status = open
  IF v_tournament.status IS DISTINCT FROM 'open' THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'registration_closed',
      'status', v_tournament.status
    );
  END IF;

  -- Deadline iš events (jei prijungtas)
  IF v_tournament.event_id IS NOT NULL THEN
    SELECT * INTO v_event
    FROM public.events
    WHERE id = v_tournament.event_id;

    IF FOUND THEN
      IF v_event.approval_status IS NOT NULL
         AND v_event.approval_status IS DISTINCT FROM 'approved'
         AND v_event.approval_status IS DISTINCT FROM 'confirmed' THEN
        RETURN jsonb_build_object(
          'success', false,
          'error', 'event_not_approved',
          'approval_status', v_event.approval_status
        );
      END IF;

      IF v_event.registration_deadline IS NOT NULL
         AND v_event.registration_deadline < NOW() THEN
        RETURN jsonb_build_object('success', false, 'error', 'deadline_passed');
      END IF;
    END IF;
  END IF;

  -- Capacity
  SELECT COUNT(*)::INTEGER INTO v_current_count
  FROM public.tournament_participants
  WHERE tournament_id = p_tournament_id;

  IF v_tournament.max_participants IS NOT NULL
     AND v_current_count >= v_tournament.max_participants THEN
    RETURN jsonb_build_object(
      'success', false,
      'error', 'tournament_full',
      'current', v_current_count,
      'max', v_tournament.max_participants
    );
  END IF;

  -- Jau užsiregistravęs
  IF EXISTS (
    SELECT 1 FROM public.tournament_participants
    WHERE tournament_id = p_tournament_id AND user_id = v_user_id
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'already_registered');
  END IF;

  -- Komanda jau užregistruota
  IF p_team_id IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.tournament_participants
    WHERE tournament_id = p_tournament_id AND team_id = p_team_id
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'team_already_registered');
  END IF;

  -- Level iš divisions JSON (jei yra)
  v_min_level := NULL;
  v_max_level := NULL;
  IF v_tournament.divisions IS NOT NULL
     AND jsonb_typeof(v_tournament.divisions) = 'array'
     AND jsonb_array_length(v_tournament.divisions) > 0 THEN
    v_div := v_tournament.divisions->0;
    IF p_division IS NOT NULL AND TRIM(p_division) <> '' THEN
      SELECT elem INTO v_div
      FROM jsonb_array_elements(v_tournament.divisions) elem
      WHERE elem->>'name' = p_division
         OR elem->>'gender' = p_division
      LIMIT 1;
      IF v_div IS NULL THEN
        v_div := v_tournament.divisions->0;
      END IF;
    END IF;
    IF v_div ? 'min_level' THEN
      v_min_level := (v_div->>'min_level')::INT;
    END IF;
    IF v_div ? 'max_level' THEN
      v_max_level := (v_div->>'max_level')::INT;
    END IF;
  END IF;

  IF v_min_level IS NOT NULL OR v_max_level IS NOT NULL
     OR COALESCE(v_tournament.min_rp, 0) > 0 THEN
    SELECT us.level, us.official_rp
    INTO v_user_level, v_user_rp
    FROM public.user_sports us
    WHERE us.user_id = v_user_id AND us.sport = v_tournament.sport
    LIMIT 1;

    IF v_user_level IS NULL THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'sport_not_registered',
        'sport', v_tournament.sport
      );
    END IF;

    IF v_min_level IS NOT NULL AND v_user_level < v_min_level THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'level_too_low',
        'user_level', v_user_level,
        'required_min', v_min_level
      );
    END IF;

    IF v_max_level IS NOT NULL AND v_user_level > v_max_level THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'level_too_high',
        'user_level', v_user_level,
        'required_max', v_max_level
      );
    END IF;

    IF COALESCE(v_tournament.min_rp, 0) > 0
       AND COALESCE(v_user_rp, 0) < v_tournament.min_rp THEN
      RETURN jsonb_build_object(
        'success', false,
        'error', 'rp_too_low',
        'user_rp', COALESCE(v_user_rp, 0),
        'required_min', v_tournament.min_rp
      );
    END IF;
  END IF;

  -- Mokėjimas (compat su admin UI: pending / paid_cash)
  IF v_tournament.entry_fee IS NOT NULL AND v_tournament.entry_fee > 0 THEN
    v_payment_status := 'pending';
  ELSE
    v_payment_status := NULL;
  END IF;

  v_display_name := NULLIF(TRIM(COALESCE(p_team_name, '')), '');
  IF v_display_name IS NULL THEN
    SELECT COALESCE(
      NULLIF(TRIM(p.nickname), ''),
      NULLIF(
        TRIM(
          COALESCE(p.name, '') ||
          CASE
            WHEN p.surname IS NOT NULL AND TRIM(p.surname) <> ''
              THEN ' ' || UPPER(LEFT(TRIM(p.surname), 1)) || '.'
            ELSE ''
          END
        ),
        ''
      ),
      'Žaidėjas'
    )
    INTO v_display_name
    FROM public.profiles p
    WHERE p.id = v_user_id;
    v_display_name := COALESCE(v_display_name, 'Žaidėjas');
  END IF;

  INSERT INTO public.tournament_participants (
    tournament_id,
    user_id,
    team_id,
    team_name,
    division,
    payment_status,
    status
  ) VALUES (
    p_tournament_id,
    v_user_id,
    p_team_id,
    v_display_name,
    p_division,
    v_payment_status,
    'active'
  )
  RETURNING id INTO v_participant_id;

  -- XP (nesugriauti registracijos jei XP failina)
  BEGIN
    PERFORM public.award_xp_by_action(v_user_id, 'tournament_registered');
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'register_for_tournament XP failed: %', SQLERRM;
  END;

  RETURN jsonb_build_object(
    'success', true,
    'participant_id', v_participant_id,
    'payment_status', v_payment_status,
    'entry_fee', v_tournament.entry_fee,
    'needs_payment', (v_payment_status = 'pending'),
    'tournament_name', v_tournament.name
  );
END;
$$;

-- 3. RPC: organizatorius pažymi grynųjų mokėjimą
CREATE OR REPLACE FUNCTION public.mark_payment_as_paid(
  p_participant_id UUID,
  p_payment_method TEXT DEFAULT 'cash'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id UUID;
  v_participant RECORD;
  v_status TEXT;
BEGIN
  v_user_id := auth.uid();
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_authenticated');
  END IF;

  SELECT
    tp.id,
    tp.tournament_id,
    tp.payment_status,
    t.owner_id
  INTO v_participant
  FROM public.tournament_participants tp
  JOIN public.tournaments t ON t.id = tp.tournament_id
  WHERE tp.id = p_participant_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'participant_not_found');
  END IF;

  IF v_participant.owner_id IS DISTINCT FROM v_user_id
     AND NOT EXISTS (
       SELECT 1 FROM public.profiles
       WHERE id = v_user_id AND is_super_admin = TRUE
     ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_authorized');
  END IF;

  v_status := CASE
    WHEN LOWER(COALESCE(p_payment_method, 'cash')) IN ('online', 'card', 'bank')
      THEN 'paid_online'
    ELSE 'paid_cash'
  END;

  UPDATE public.tournament_participants
  SET
    payment_status = v_status,
    paid_at = NOW(),
    paid_by = v_user_id
  WHERE id = p_participant_id;

  RETURN jsonb_build_object(
    'success', true,
    'payment_status', v_status,
    'method', p_payment_method
  );
END;
$$;

-- 4. RLS: INSERT tik per SECURITY DEFINER RPC; UPDATE — savininkas / super admin
DROP POLICY IF EXISTS "Users can register themselves" ON public.tournament_participants;
DROP POLICY IF EXISTS "Anyone can insert participants" ON public.tournament_participants;
DROP POLICY IF EXISTS "tp_insert_self" ON public.tournament_participants;
DROP POLICY IF EXISTS "Users update own participation" ON public.tournament_participants;
DROP POLICY IF EXISTS "tp_update_owner_or_self" ON public.tournament_participants;
DROP POLICY IF EXISTS "Organizer manages participants" ON public.tournament_participants;
DROP POLICY IF EXISTS "Users view all participants" ON public.tournament_participants;
DROP POLICY IF EXISTS "tp_select" ON public.tournament_participants;
DROP POLICY IF EXISTS "tp_delete_owner" ON public.tournament_participants;

CREATE POLICY "tp_select" ON public.tournament_participants
  FOR SELECT TO authenticated
  USING (true);

-- UPDATE: tik owner / super admin (užrakina final_place self-edit)
CREATE POLICY "tp_update_owner_or_admin" ON public.tournament_participants
  FOR UPDATE TO authenticated
  USING (
    public.is_tournament_owner(tournament_id, auth.uid())
    OR EXISTS (
      SELECT 1 FROM public.profiles
      WHERE id = auth.uid() AND is_super_admin = TRUE
    )
  )
  WITH CHECK (
    public.is_tournament_owner(tournament_id, auth.uid())
    OR EXISTS (
      SELECT 1 FROM public.profiles
      WHERE id = auth.uid() AND is_super_admin = TRUE
    )
  );

-- DELETE: savininkas / super admin / pats dalyvis (leave)
CREATE POLICY "tp_delete_self_owner_or_admin" ON public.tournament_participants
  FOR DELETE TO authenticated
  USING (
    user_id = auth.uid()
    OR public.is_tournament_owner(tournament_id, auth.uid())
    OR EXISTS (
      SELECT 1 FROM public.profiles
      WHERE id = auth.uid() AND is_super_admin = TRUE
    )
  );

GRANT EXECUTE ON FUNCTION public.register_for_tournament(UUID, TEXT, TEXT, UUID)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.mark_payment_as_paid(UUID, TEXT)
  TO authenticated;
