-- =============================================================================
-- Saugumas (C dalis): RLS sutvarkymas — matches, tournaments,
-- tournament_participants ir sugedusi can_manage_tournament().
--
-- Kas buvo produkcijoje (2026-12-21):
--   * matches: trys ALL politikos ("Leisti viską" USING true rolei public —
--     net anon galėjo keisti/trinti bet kurį mačą; "Leisti viską su mačais",
--     "Viskas leistina matches" — bet kuris prisijungęs) + SELECT anon'ui.
--   * can_manage_tournament(uuid) visada lūžo: "function
--     public.is_tournament_owner(uuid) is not unique" (dvi versijos:
--     (uuid) ir (uuid, uuid DEFAULT auth.uid())).
--   * tournaments_select_temp (USING true) anuliavo tournaments_select_visible
--     — visų juodraščiai matėsi visiems.
--   * tournament_participants INSERT "Anyone can join" / "Leisti registruotis":
--     WITH CHECK true rolei public (net anon, ir galima registruoti kitą).
--
-- Kliento keliai, kurie turi likti leidžiami (patikrinta lib/):
--   INSERT matches:
--     - open_matches_screen / feed_service.joinOpenMatch / demo_flow_service:
--       kvietėjas yra player1 arba player2, be turnyro;
--     - ladder_tab: iššūkis turnyre — kvietėjas player1 ir turnyro dalyvis;
--     - blitz_service (generateMatches, playoff, next round): Blitz lobby
--       šeimininkas arba super admin (autoplay), mačai su match_details.lobby_id;
--     - tournament_engine / admin ekranai: turnyro savininkas / admin.
--   UPDATE matches:
--     - žaidėjai savo mačuose (rezultatai, pasiūlymai, ginčai);
--     - komandų žaidėjai (match_details.team1_players/team2_players);
--     - Blitz šeimininkas įveda bet kurio lobby mačo rezultatą;
--     - turnyro savininkas / admin;
--     - SVARBU: tournament_engine.moveWinnerToNextRound /
--       reconcileBracketAdvances kviečia ir eilinis žaidėjas (ar net žiūrovas)
--       — jis įrašo laimėtoją į KITO raundo mačą, kuriame pats nedalyvauja;
--       MatchAutoActivateService.processForTournament keičia pending → active
--       visiems turnyro mačams. Šiems keliams paliktas siauras kelias:
--       can_update_match() leidžia atnaujinti dar nežaistą (pending/scheduled)
--       turnyro mačą, o trigeris qort_guard_match_update leidžia tik
--       užpildyti tuščią žaidėjo vietą teisėtu laimėtoju (ar placement mačuose
--       — pralaimėtoju) ir pending → active po numatyto laiko + 15 min.
--       Visi kiti tokio kvietėjo pakeitimai tyliai atstatomi.
--   DELETE matches: tik tournament_engine / admin ekranai (valdytojas).
--   tournament_participants INSERT: klientas tiesiogiai neįterpia —
--     register_for_tournament ir join_bots_to_tournament yra SECURITY DEFINER
--     (savininkas postgres, RLS netaikoma).
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. can_manage_tournament(): pašalinamas dviprasmiškumas
-- -----------------------------------------------------------------------------
-- Pirma perrašome can_manage_tournament, kad nebekviestų dviprasmiškos
-- is_tournament_owner(x); tada pašaliname vienparametrę versiją. Kvietimai
-- is_tournament_owner(x) (jei kur liktų) pereina į (uuid, uuid DEFAULT
-- auth.uid()) — ta pati prasmė. Politikos naudoja dviparametrę versiją.
CREATE OR REPLACE FUNCTION public.can_manage_tournament(p_tournament_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.qort_caller_manages_tournament(p_tournament_id);
$$;

DROP FUNCTION IF EXISTS public.is_tournament_owner(uuid);

-- -----------------------------------------------------------------------------
-- 2. Pagalbinės funkcijos mačų teisėms
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_caller_is_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.is_platform_admin() OR public.qort_caller_is_super_admin();
$$;

-- Ar jsonb masyve (team1_players / team2_players) yra kvietėjo id.
CREATE OR REPLACE FUNCTION public.qort_jsonb_has_caller(p_list jsonb)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT auth.uid() IS NOT NULL
     AND jsonb_typeof(p_list) = 'array'
     AND p_list ? auth.uid()::text;
$$;

CREATE OR REPLACE FUNCTION public.qort_caller_hosts_lobby(p_lobby_id text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p_lobby_id IS NOT NULL
     AND auth.uid() IS NOT NULL
     AND EXISTS (
       SELECT 1 FROM public.blitz_lobbies l
       WHERE l.id::text = p_lobby_id AND l.host_id = auth.uid()
     );
$$;

CREATE OR REPLACE FUNCTION public.qort_caller_in_tournament(p_tournament_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT auth.uid() IS NOT NULL
     AND EXISTS (
       SELECT 1 FROM public.tournament_participants tp
       WHERE tp.tournament_id = p_tournament_id AND tp.user_id = auth.uid()
     );
$$;

-- Pilna mačo kontrolė: admin, mačo žaidėjas, komandos žaidėjas,
-- turnyro valdytojas arba Blitz lobby šeimininkas.
CREATE OR REPLACE FUNCTION public.qort_caller_controls_match(
  p_tournament_id uuid,
  p_player1_id uuid,
  p_player2_id uuid,
  p_details jsonb
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT auth.uid() IS NOT NULL AND (
       public.qort_caller_is_admin()
    OR auth.uid() = p_player1_id
    OR auth.uid() = p_player2_id
    OR public.qort_jsonb_has_caller(p_details -> 'team1_players')
    OR public.qort_jsonb_has_caller(p_details -> 'team2_players')
    OR (p_tournament_id IS NOT NULL
        AND public.qort_caller_manages_tournament(p_tournament_id))
    OR public.qort_caller_hosts_lobby(p_details ->> 'lobby_id')
  );
$$;

-- Ar žaidėjas teisėtai patenka į tuščią turnyro mačo vietą: jis laimėjo
-- užbaigtą to paties turnyro ir etapo mačą, o placement raunduose (>= 50:
-- 3/5/7 vietos, legacy 51/52) — ir pralaimėjo jį.
CREATE OR REPLACE FUNCTION public.qort_is_bracket_advancer(
  p_tournament_id uuid,
  p_stage text,
  p_target_round integer,
  p_player_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p_tournament_id IS NOT NULL
     AND p_player_id IS NOT NULL
     AND EXISTS (
       SELECT 1 FROM public.matches m
       WHERE m.tournament_id = p_tournament_id
         AND m.stage IS NOT DISTINCT FROM p_stage
         AND m.status = 'completed'
         AND (
           m.winner_id = p_player_id
           OR (COALESCE(p_target_round, 0) >= 50
               AND p_player_id IN (m.player1_id, m.player2_id))
         )
     );
$$;

-- UPDATE politikos sąlyga. Pilna kontrolė — kaip qort_caller_controls_match;
-- be to, bet kuris prisijungęs gali bandyti atnaujinti dar nežaistą turnyro
-- mačą (braketo užpildymas / aktyvavimas) — ką būtent, riboja trigeris.
CREATE OR REPLACE FUNCTION public.can_update_match(p_match_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT auth.uid() IS NOT NULL AND COALESCE((
    SELECT public.qort_caller_controls_match(
             m.tournament_id, m.player1_id, m.player2_id, m.match_details)
        OR (m.tournament_id IS NOT NULL
            AND COALESCE(m.status, 'pending') IN ('pending', 'scheduled'))
    FROM public.matches m
    WHERE m.id = p_match_id
  ), false);
$$;

REVOKE EXECUTE ON FUNCTION public.qort_caller_is_admin() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.qort_jsonb_has_caller(jsonb) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.qort_caller_hosts_lobby(text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.qort_caller_in_tournament(uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.qort_caller_controls_match(uuid, uuid, uuid, jsonb) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.qort_is_bracket_advancer(uuid, text, integer, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qort_caller_is_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION public.qort_jsonb_has_caller(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.qort_caller_hosts_lobby(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.qort_caller_in_tournament(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.qort_caller_controls_match(uuid, uuid, uuid, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.qort_is_bracket_advancer(uuid, text, integer, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_update_match(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_manage_tournament(uuid) TO authenticated;

-- -----------------------------------------------------------------------------
-- 3. Trigeris: ką gali keisti ne pilną kontrolę turintis kvietėjas
-- -----------------------------------------------------------------------------
-- Ne SECURITY DEFINER: qort_is_client_call() turi matyti tikrąjį current_user.
-- SECURITY DEFINER RPC (auto_play_tournament_matches, auto_complete_... ir
-- pan.) ir service_role praeina nepakeisti.
CREATE OR REPLACE FUNCTION public.qort_guard_match_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_row public.matches;
  v_when timestamptz;
BEGIN
  IF NOT public.qort_is_client_call()
     OR public.qort_caller_controls_match(
          OLD.tournament_id, OLD.player1_id, OLD.player2_id, OLD.match_details)
  THEN
    RETURN NEW;
  END IF;

  -- Siauras kelias: pradedame nuo senos eilutės ir priimame tik leistinus
  -- pakeitimus. Visa kita tyliai atstatoma (kaip A dalies trigeriuose).
  v_row := OLD;
  v_row.updated_at := NEW.updated_at;

  IF NEW.player1_id IS DISTINCT FROM OLD.player1_id
     AND OLD.player1_id IS NULL
     AND public.qort_is_bracket_advancer(
           OLD.tournament_id, OLD.stage, OLD.round, NEW.player1_id)
  THEN
    v_row.player1_id := NEW.player1_id;
  END IF;

  IF NEW.player2_id IS DISTINCT FROM OLD.player2_id
     AND OLD.player2_id IS NULL
     AND public.qort_is_bracket_advancer(
           OLD.tournament_id, OLD.stage, OLD.round, NEW.player2_id)
  THEN
    v_row.player2_id := NEW.player2_id;
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status THEN
    v_when := COALESCE(OLD.scheduled_time, OLD.match_date);
    IF NEW.status = 'pending'
       AND v_row.player1_id IS NOT NULL
       AND v_row.player2_id IS NOT NULL THEN
      v_row.status := 'pending';
    ELSIF NEW.status = 'active'
          AND OLD.status = 'pending'
          AND v_when IS NOT NULL
          AND now() > v_when + interval '15 minutes' THEN
      v_row.status := 'active';
    END IF;
  END IF;

  RETURN v_row;
END;
$$;

DROP TRIGGER IF EXISTS qort_guard_match_update ON public.matches;
CREATE TRIGGER qort_guard_match_update
  BEFORE UPDATE ON public.matches
  FOR EACH ROW EXECUTE FUNCTION public.qort_guard_match_update();

-- -----------------------------------------------------------------------------
-- 4. matches politikos
-- -----------------------------------------------------------------------------
DROP POLICY IF EXISTS "Leisti viską" ON public.matches;
DROP POLICY IF EXISTS "Leisti viską su mačais" ON public.matches;
DROP POLICY IF EXISTS "Viskas leistina matches" ON public.matches;
DROP POLICY IF EXISTS "Public read matches" ON public.matches;
DROP POLICY IF EXISTS "Public view matches" ON public.matches;
DROP POLICY IF EXISTS "Players can update their matches" ON public.matches;
DROP POLICY IF EXISTS matches_select_authenticated ON public.matches;
DROP POLICY IF EXISTS matches_insert_manager ON public.matches;
DROP POLICY IF EXISTS matches_insert_scoped ON public.matches;
DROP POLICY IF EXISTS matches_update_players_or_manager ON public.matches;
DROP POLICY IF EXISTS matches_update_scoped ON public.matches;
DROP POLICY IF EXISTS matches_delete_manager ON public.matches;

ALTER TABLE public.matches ENABLE ROW LEVEL SECURITY;

-- Programėlė veikia tik prisijungus (AuthGate), todėl anon skaitymas nereikalingas.
CREATE POLICY matches_select_authenticated ON public.matches
  FOR SELECT TO authenticated
  USING (true);

CREATE POLICY matches_insert_scoped ON public.matches
  FOR INSERT TO authenticated
  WITH CHECK (
    public.qort_caller_is_admin()
    -- turnyro savininkas (tournament_engine, admin ekranai)
    OR (tournament_id IS NOT NULL
        AND public.qort_caller_manages_tournament(tournament_id))
    -- Blitz lobby šeimininkas (visi lobby mačai kuriami jo vardu)
    OR (match_details ->> 'lobby_id' IS NOT NULL
        AND public.qort_caller_hosts_lobby(match_details ->> 'lobby_id'))
    -- žaidėjas: draugiškas mačas / atviras skelbimas / ladder iššūkis.
    -- Lobby mačų žaidėjas pats kurti negali (kitaip galėtų fabrikuoti
    -- Blitz mačus BP gavimui) — juos kuria tik šeimininkas.
    OR (match_details ->> 'lobby_id' IS NULL
        AND (auth.uid() = player1_id
             OR auth.uid() = player2_id
             OR public.qort_jsonb_has_caller(match_details -> 'team1_players')
             OR public.qort_jsonb_has_caller(match_details -> 'team2_players'))
        AND (tournament_id IS NULL
             OR public.qort_caller_in_tournament(tournament_id)))
  );

CREATE POLICY matches_update_scoped ON public.matches
  FOR UPDATE TO authenticated
  USING (public.can_update_match(id))
  WITH CHECK (public.can_update_match(id));

CREATE POLICY matches_delete_manager ON public.matches
  FOR DELETE TO authenticated
  USING (
    public.qort_caller_is_admin()
    OR (tournament_id IS NOT NULL
        AND public.qort_caller_manages_tournament(tournament_id))
  );

-- -----------------------------------------------------------------------------
-- 5. tournaments: laikina "visi mato viską" politika
-- -----------------------------------------------------------------------------
-- Klientas nuo jos nepriklauso: visi nauji turnyrai kuriami su event_id
-- (create_tournament_screen), o matomumą lemia tournaments_select_visible
-- (patvirtintas renginys / savininkas / super admin / standalone open...).
DROP POLICY IF EXISTS tournaments_select_temp ON public.tournaments;

-- -----------------------------------------------------------------------------
-- 6. tournament_participants INSERT
-- -----------------------------------------------------------------------------
-- Registracija eina per register_for_tournament RPC (talpa, RP/XP ribos,
-- mokėjimo statusas), botai — per join_bots_to_tournament. Abi SECURITY
-- DEFINER, todėl joms ši politika netaikoma. Tiesiogiai įterpti gali tik
-- turnyro valdytojas (savininkas / admin / super admin); savęs įterpimas
-- tiesiogiai nebeleidžiamas, nes apeitų RPC patikras ir payment_status.
DROP POLICY IF EXISTS "Anyone can join" ON public.tournament_participants;
DROP POLICY IF EXISTS "Leisti registruotis" ON public.tournament_participants;
DROP POLICY IF EXISTS tp_insert_manager ON public.tournament_participants;

CREATE POLICY tp_insert_manager ON public.tournament_participants
  FOR INSERT TO authenticated
  WITH CHECK (public.qort_caller_manages_tournament(tournament_id));
