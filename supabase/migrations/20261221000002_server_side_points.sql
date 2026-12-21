-- =============================================================================
-- Saugumas (B dalis): taškai skiriami tik serveryje.
--
-- Iki šiol klientas pats kvietė award_points / award_user_sport_rp /
-- increment_* su bet kokiu vartotoju ir bet kokia suma (EXECUTE turėjo PUBLIC).
--
-- Dabar:
--   * senosios „skirk N taškų vartotojui X“ funkcijos klientui nepasiekiamos;
--   * klientas kviečia tik funkcijas, kurios pačios nustato, kam ir kiek:
--       claim_action_xp            — XP už paties vartotojo veiksmą (1 kartą
--                                    vienam objektui + dienos limitas)
--       claim_open_match_join_xp   — XP abiem pusėms prisijungus prie skelbimo
--       award_blitz_match_points   — BP/XP po Blitz mačo (1 kartą mačui)
--       finalize_tournament_results— turnyro vietos + RP (tik valdytojas,
--                                    RP skaičiuoja serveris)
--
-- SVARBU: taikyti kartu su nauja kliento versija (senas klientas kviečia
-- award_points tiesiogiai — po šios migracijos tie kvietimai bus atmesti).
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Senosios funkcijos — tik serveriui
-- -----------------------------------------------------------------------------
REVOKE EXECUTE ON FUNCTION public.award_points(uuid, text, integer, text, text, uuid, text, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.award_user_sport_rp(uuid, text, integer, text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.award_xp_by_action(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.increment_profile_xp(uuid, integer) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.increment_blitz_points(uuid, integer) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.distribute_match_xp(uuid) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.distribute_tournament_rp(uuid) FROM PUBLIC, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. Pagalbinės
-- -----------------------------------------------------------------------------
-- Kiek kartų vartotojas šiandien (Vilniaus laiku) gavo taškų už veiksmą.
CREATE OR REPLACE FUNCTION public.qort_ledger_count_today(
  p_user_id uuid,
  p_action_code text
)
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COUNT(*)::int
  FROM public.points_ledger
  WHERE user_id = p_user_id
    AND action_code = p_action_code
    AND created_at >= (date_trunc('day', now() AT TIME ZONE 'Europe/Vilnius')
                       AT TIME ZONE 'Europe/Vilnius');
$$;

CREATE OR REPLACE FUNCTION public.qort_ledger_has(
  p_user_id uuid,
  p_action_code text,
  p_reference_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.points_ledger
    WHERE user_id = p_user_id
      AND action_code = p_action_code
      AND reference_id = p_reference_id
  );
$$;

REVOKE EXECUTE ON FUNCTION public.qort_ledger_count_today(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.qort_ledger_has(uuid, text, uuid) FROM PUBLIC, anon, authenticated;

-- XP pagal xp_rules (vidinė, be leidimų klientui). Grąžina skirtą XP.
CREATE OR REPLACE FUNCTION public.qort_grant_xp(
  p_user_id uuid,
  p_action_code text,
  p_reference_id uuid,
  p_reference_type text,
  p_metadata jsonb DEFAULT '{}'::jsonb
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_amount integer;
  v_label text;
BEGIN
  SELECT xp_amount, description INTO v_amount, v_label
  FROM public.xp_rules
  WHERE action_code = p_action_code
  LIMIT 1;

  IF COALESCE(v_amount, 0) <= 0 THEN
    RETURN 0;
  END IF;

  PERFORM public.award_points(
    p_user_id, 'xp', v_amount, p_action_code,
    COALESCE(v_label, p_action_code),
    p_reference_id, p_reference_type,
    COALESCE(p_metadata, '{}'::jsonb)
  );
  RETURN v_amount;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.qort_grant_xp(uuid, text, uuid, text, jsonb) FROM PUBLIC, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 3. claim_action_xp — XP už paties vartotojo veiksmą
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.claim_action_xp(
  p_action_code text,
  p_reference_id uuid
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_ok boolean := false;
  v_daily_cap integer;
  v_ref_type text;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;
  IF p_reference_id IS NULL THEN
    RETURN 0;
  END IF;

  CASE p_action_code
    WHEN 'open_match_created' THEN
      v_daily_cap := 1;
      v_ref_type := 'open_match';
      SELECT EXISTS (
        SELECT 1 FROM public.open_matches
        WHERE id = p_reference_id AND creator_id = v_uid
      ) INTO v_ok;
    WHEN 'blitz_lobby_created' THEN
      v_daily_cap := 8;
      v_ref_type := 'blitz_lobby';
      SELECT EXISTS (
        SELECT 1 FROM public.blitz_lobbies
        WHERE id = p_reference_id AND host_id = v_uid
      ) INTO v_ok;
    WHEN 'blitz_lobby_joined' THEN
      v_daily_cap := 10;
      v_ref_type := 'blitz_lobby';
      SELECT EXISTS (
        SELECT 1
        FROM public.blitz_participants bp
        JOIN public.blitz_lobbies bl ON bl.id = bp.lobby_id
        WHERE bp.lobby_id = p_reference_id
          AND bp.user_id = v_uid
          AND bl.host_id IS DISTINCT FROM v_uid
      ) INTO v_ok;
    WHEN 'external_result_added' THEN
      v_daily_cap := 5;
      v_ref_type := 'external_record';
      SELECT EXISTS (
        SELECT 1 FROM public.external_records
        WHERE id = p_reference_id AND user_id = v_uid
      ) INTO v_ok;
    ELSE
      RAISE EXCEPTION 'action % cannot be claimed by client', p_action_code
        USING ERRCODE = '42501';
  END CASE;

  IF NOT v_ok THEN
    RETURN 0;
  END IF;

  -- Lygiagretūs kvietimai tam pačiam vartotojui ir veiksmui eina paeiliui
  PERFORM pg_advisory_xact_lock(hashtext(v_uid::text || ':' || p_action_code));

  IF public.qort_ledger_has(v_uid, p_action_code, p_reference_id) THEN
    RETURN 0;
  END IF;
  IF public.qort_ledger_count_today(v_uid, p_action_code) >= v_daily_cap THEN
    RETURN 0;
  END IF;

  RETURN public.qort_grant_xp(
    v_uid, p_action_code, p_reference_id, v_ref_type,
    jsonb_build_object('source', 'claim_action_xp')
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.claim_action_xp(text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_action_xp(text, uuid) TO authenticated;

-- -----------------------------------------------------------------------------
-- 4. claim_open_match_join_xp — prisijungus prie atviro skelbimo XP abiem
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.claim_open_match_join_xp(p_notice_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_notice record;
  v_awarded integer := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_notice FROM public.open_matches WHERE id = p_notice_id;
  IF NOT FOUND OR v_notice.creator_id IS NULL OR v_notice.creator_id = v_uid THEN
    RETURN 0;
  END IF;

  -- Turi egzistuoti mačas tarp skelbimo autoriaus ir prisijungusio
  IF NOT EXISTS (
    SELECT 1 FROM public.matches
    WHERE player1_id = v_notice.creator_id
      AND player2_id = v_uid
      AND tournament_id IS NULL
      AND created_at >= v_notice.created_at
  ) THEN
    RETURN 0;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('open_match_joined:' || p_notice_id::text));

  -- Tik pirmas prisijungęs prie skelbimo gauna XP
  IF EXISTS (
    SELECT 1 FROM public.points_ledger
    WHERE action_code = 'open_match_joined'
      AND reference_id = p_notice_id
      AND user_id <> v_notice.creator_id
  ) THEN
    RETURN 0;
  END IF;

  IF public.qort_ledger_count_today(v_uid, 'open_match_joined') < 5 THEN
    v_awarded := public.qort_grant_xp(
      v_uid, 'open_match_joined', p_notice_id, 'open_match',
      jsonb_build_object('source', 'claim_open_match_join_xp', 'role', 'joiner')
    );
  END IF;

  IF NOT public.qort_ledger_has(v_notice.creator_id, 'open_match_joined', p_notice_id) THEN
    PERFORM public.qort_grant_xp(
      v_notice.creator_id, 'open_match_joined', p_notice_id, 'open_match',
      jsonb_build_object('source', 'claim_open_match_join_xp', 'role', 'creator')
    );
  END IF;

  RETURN v_awarded;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.claim_open_match_join_xp(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_open_match_join_xp(uuid) TO authenticated;

-- -----------------------------------------------------------------------------
-- 5. award_blitz_match_points — BP + XP po Blitz mačo
-- -----------------------------------------------------------------------------
-- Laimėtojams 50 BP + blitz_match_won XP, pralaimėjusiems 10 BP +
-- blitz_match_lost XP. Kiekvienam žaidėjui tik 1 kartą mačui; žaidėjas turi
-- būti lobby dalyvis; vienam lobby ne daugiau apdovanotų mačų nei
-- (dalyvių skaičius + 3); per dieną ne daugiau 30.
CREATE OR REPLACE FUNCTION public.award_blitz_match_points(p_match_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_match record;
  v_details jsonb;
  v_lobby_id uuid;
  v_host_id uuid;
  v_winners uuid[];
  v_losers uuid[];
  v_player uuid;
  v_is_winner boolean;
  v_lobby_cap integer;
  v_awarded integer := 0;
  v_bp integer;
  v_bp_code text;
  v_bp_label text;
  v_xp_code text;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_match FROM public.matches WHERE id = p_match_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_found');
  END IF;

  v_details := COALESCE(v_match.match_details, '{}'::jsonb);
  IF v_details->>'match_type' IS DISTINCT FROM 'blitz'
     OR v_match.status IS DISTINCT FROM 'completed' THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_completed_blitz');
  END IF;

  BEGIN
    v_lobby_id := (v_details->>'lobby_id')::uuid;
  EXCEPTION WHEN others THEN
    v_lobby_id := NULL;
  END;
  IF v_lobby_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'no_lobby');
  END IF;

  SELECT host_id INTO v_host_id FROM public.blitz_lobbies WHERE id = v_lobby_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'no_lobby');
  END IF;

  IF v_details ? 'team1_id' THEN
    IF v_details->>'winner_team_id' IS NULL THEN
      RETURN jsonb_build_object('success', false, 'error', 'no_winner');
    END IF;
    IF v_details->>'winner_team_id' = v_details->>'team1_id' THEN
      v_winners := ARRAY(SELECT jsonb_array_elements_text(COALESCE(v_details->'team1_players', '[]'::jsonb))::uuid);
      v_losers  := ARRAY(SELECT jsonb_array_elements_text(COALESCE(v_details->'team2_players', '[]'::jsonb))::uuid);
    ELSE
      v_winners := ARRAY(SELECT jsonb_array_elements_text(COALESCE(v_details->'team2_players', '[]'::jsonb))::uuid);
      v_losers  := ARRAY(SELECT jsonb_array_elements_text(COALESCE(v_details->'team1_players', '[]'::jsonb))::uuid);
    END IF;
  ELSE
    IF v_match.winner_id IS NULL OR v_match.player1_id IS NULL OR v_match.player2_id IS NULL THEN
      RETURN jsonb_build_object('success', false, 'error', 'no_winner');
    END IF;
    v_winners := ARRAY[v_match.winner_id];
    v_losers := ARRAY[CASE WHEN v_match.winner_id = v_match.player1_id
                           THEN v_match.player2_id ELSE v_match.player1_id END];
  END IF;

  -- Kviesti gali mačo žaidėjas arba lobby šeimininkas
  IF NOT (v_uid = ANY (v_winners) OR v_uid = ANY (v_losers) OR v_uid = v_host_id) THEN
    RAISE EXCEPTION 'not a participant of this match' USING ERRCODE = '42501';
  END IF;

  SELECT COUNT(*)::int + 3 INTO v_lobby_cap
  FROM public.blitz_participants WHERE lobby_id = v_lobby_id;

  FOREACH v_player IN ARRAY (v_winners || v_losers) LOOP
    CONTINUE WHEN v_player IS NULL;
    v_is_winner := v_player = ANY (v_winners);
    v_bp := CASE WHEN v_is_winner THEN 50 ELSE 10 END;
    v_bp_code := CASE WHEN v_is_winner THEN 'blitz_bp_won' ELSE 'blitz_bp_lost' END;
    v_bp_label := CASE WHEN v_is_winner THEN 'Blitz laimėjimas' ELSE 'Blitz pralaimėjimas' END;
    v_xp_code := CASE WHEN v_is_winner THEN 'blitz_match_won' ELSE 'blitz_match_lost' END;

    -- Žaidėjas turi būti lobby dalyvis
    CONTINUE WHEN NOT EXISTS (
      SELECT 1 FROM public.blitz_participants
      WHERE lobby_id = v_lobby_id AND user_id = v_player
    );

    PERFORM pg_advisory_xact_lock(hashtext(v_player::text || ':blitz_match'));

    -- Jau apdovanotas už šį mačą
    CONTINUE WHEN EXISTS (
      SELECT 1 FROM public.points_ledger
      WHERE user_id = v_player
        AND point_type = 'bp'
        AND reference_id = p_match_id
    );

    -- Lobby ir dienos limitai
    CONTINUE WHEN (
      SELECT COUNT(*) FROM public.points_ledger
      WHERE user_id = v_player
        AND point_type = 'bp'
        AND reference_type = 'blitz_match'
        AND metadata->>'lobby_id' = v_lobby_id::text
    ) >= v_lobby_cap;
    CONTINUE WHEN (
      public.qort_ledger_count_today(v_player, 'blitz_bp_won')
      + public.qort_ledger_count_today(v_player, 'blitz_bp_lost')
    ) >= 30;

    PERFORM public.award_points(
      v_player, 'bp', v_bp, v_bp_code, v_bp_label,
      p_match_id, 'blitz_match',
      jsonb_build_object('source', 'award_blitz_match_points', 'lobby_id', v_lobby_id)
    );
    PERFORM public.qort_grant_xp(
      v_player, v_xp_code, p_match_id, 'blitz_match',
      jsonb_build_object('source', 'award_blitz_match_points', 'lobby_id', v_lobby_id)
    );
    v_awarded := v_awarded + 1;
  END LOOP;

  RETURN jsonb_build_object('success', true, 'awarded_players', v_awarded);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.award_blitz_match_points(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.award_blitz_match_points(uuid) TO authenticated;

-- -----------------------------------------------------------------------------
-- 6. finalize_tournament_results — vietos + RP, turnyras uždaromas
-- -----------------------------------------------------------------------------
-- p_results: [{"participant_id": uuid, "final_place": int, "earned_xp": int}, ...]
-- Vietas nustato valdytojas (jas skaičiuoja turnyro variklis), RP skaičiuoja
-- serveris pagal vietą ir fondą (tos pačios juostos kaip RpCalculator).
-- Individualus RP fondas (rp_value) galioja tik patvirtintiems renginiams
-- arba administratorių turnyrams; kitaip — dalyvių sk. × 10.
CREATE OR REPLACE FUNCTION public.qort_rp_for_place(p_place integer, p_pool integer)
RETURNS integer
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE WHEN p_pool <= 0 THEN 1 ELSE GREATEST(1, ROUND(p_pool * (
    CASE
      WHEN p_place <= 0 THEN 0.001
      WHEN p_place = 1 THEN 0.25
      WHEN p_place = 2 THEN 0.15
      WHEN p_place <= 4 THEN 0.08
      WHEN p_place <= 8 THEN 0.04
      WHEN p_place <= 16 THEN 0.02
      WHEN p_place <= 32 THEN 0.01
      WHEN p_place <= 64 THEN 0.005
      WHEN p_place <= 128 THEN 0.0025
      ELSE 0.001
    END))::int) END;
$$;

CREATE OR REPLACE FUNCTION public.finalize_tournament_results(
  p_tournament_id uuid,
  p_results jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_t record;
  v_count integer;
  v_pool integer;
  v_trusted_pool boolean;
  v_item jsonb;
  v_participant record;
  v_place integer;
  v_xp integer;
  v_rp integer;
  v_awarded integer := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_t FROM public.tournaments WHERE id = p_tournament_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_found');
  END IF;

  IF NOT public.qort_caller_manages_tournament(p_tournament_id) THEN
    RAISE EXCEPTION 'only tournament managers can finalize' USING ERRCODE = '42501';
  END IF;

  IF v_t.status IN ('finished', 'completed') THEN
    RETURN jsonb_build_object('success', false, 'error', 'already_finished');
  END IF;

  IF jsonb_typeof(p_results) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'p_results must be a JSON array';
  END IF;

  SELECT COUNT(*)::int INTO v_count
  FROM public.tournament_participants WHERE tournament_id = p_tournament_id;
  IF v_count = 0 THEN
    RETURN jsonb_build_object('success', false, 'error', 'no_participants');
  END IF;

  v_trusted_pool := EXISTS (
      SELECT 1 FROM public.events e
      WHERE e.id = v_t.event_id AND e.approval_status = 'approved'
    )
    OR EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = v_t.owner_id
        AND (p.is_super_admin = true OR p.is_admin = true
             OR lower(coalesce(p.role, '')) IN ('admin', 'superadmin'))
    );

  IF COALESCE(v_t.rp_value, 0) > 0 AND v_trusted_pool THEN
    v_pool := v_t.rp_value;
  ELSE
    v_pool := GREATEST(v_count, 2) * 10;
  END IF;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_results) LOOP
    SELECT * INTO v_participant
    FROM public.tournament_participants
    WHERE id = (v_item->>'participant_id')::uuid
      AND tournament_id = p_tournament_id;
    CONTINUE WHEN NOT FOUND;

    v_place := LEAST(GREATEST(COALESCE((v_item->>'final_place')::int, v_count), 1), v_count);
    v_xp := LEAST(GREATEST(COALESCE((v_item->>'earned_xp')::int, 0), 0), 10000);
    v_rp := public.qort_rp_for_place(v_place, v_pool);

    UPDATE public.tournament_participants
    SET final_place = v_place,
        earned_rp = v_rp,
        earned_xp = v_xp
    WHERE id = v_participant.id;

    IF v_participant.user_id IS NOT NULL THEN
      PERFORM public.award_user_sport_rp(
        v_participant.user_id,
        COALESCE(v_t.sport, 'Tenisas'),
        v_rp,
        COALESCE(v_t.name, 'Turnyras')
      );
      v_awarded := v_awarded + 1;
    END IF;
  END LOOP;

  UPDATE public.tournaments
  SET status = 'finished',
      finished_at = COALESCE(finished_at, NOW())
  WHERE id = p_tournament_id;

  RETURN jsonb_build_object(
    'success', true,
    'pool', v_pool,
    'awarded', v_awarded,
    'participant_count', v_count
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.finalize_tournament_results(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finalize_tournament_results(uuid, jsonb) TO authenticated;
