-- =============================================================================
-- Turnyro padėjėjai: valdytojas prideda žmones, kurie veda rezultatus ir mačų
-- laikus. Mokėjimai, dalyviai, etapai, perdavimas, užbaigimas ir atšaukimas
-- lieka tik valdytojui — todėl qort_caller_manages_tournament() nekeičiama, o
-- padėjėjui yra atskira, siauresnė qort_caller_helps_tournament().
-- =============================================================================
BEGIN;

CREATE TABLE IF NOT EXISTS public.tournament_helpers (
  tournament_id uuid NOT NULL REFERENCES public.tournaments(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  added_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tournament_id, user_id)
);
CREATE INDEX IF NOT EXISTS idx_tournament_helpers_user
  ON public.tournament_helpers (user_id);

ALTER TABLE public.tournament_helpers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.tournament_helpers FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.tournament_helpers TO authenticated;

DROP POLICY IF EXISTS tournament_helpers_select ON public.tournament_helpers;
CREATE POLICY tournament_helpers_select ON public.tournament_helpers
  FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.qort_caller_manages_tournament(tournament_id));

CREATE OR REPLACE FUNCTION public.qort_caller_helps_tournament(p_tournament_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.tournament_helpers h
    WHERE h.tournament_id = p_tournament_id AND h.user_id = auth.uid()
  );
$$;

-- Kuo prisijungęs vartotojas yra šiame turnyre: manager, helper arba NULL.
CREATE OR REPLACE FUNCTION public.tournament_role(p_tournament_id uuid)
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
    WHEN public.qort_caller_manages_tournament(p_tournament_id) THEN 'manager'
    WHEN public.qort_caller_helps_tournament(p_tournament_id) THEN 'helper'
  END;
$$;

-- Be paieškos — turnyro padėjėjai, su paieška — visi atitinkantys vartotojai.
CREATE OR REPLACE FUNCTION public.list_tournament_helpers(
  p_tournament_id uuid,
  p_query text DEFAULT NULL
)
RETURNS TABLE (user_id uuid, display_name text, nickname text, is_helper boolean)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_q text := NULLIF(btrim(p_query), '');
BEGIN
  IF NOT public.qort_caller_manages_tournament(p_tournament_id) THEN
    RAISE EXCEPTION 'Padėjėjus skiria tik turnyro organizatorius' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT p.id, btrim(concat_ws(' ', p.name, p.surname)), p.nickname::text,
         h.user_id IS NOT NULL
  FROM public.profiles p
  LEFT JOIN public.tournament_helpers h
    ON h.user_id = p.id AND h.tournament_id = p_tournament_id
  WHERE CASE WHEN v_q IS NULL THEN h.user_id IS NOT NULL
             ELSE COALESCE(p.is_test_bot, false) = false
              AND p.id IS DISTINCT FROM (SELECT t.owner_id FROM public.tournaments t
                                         WHERE t.id = p_tournament_id)
              AND strpos(lower(concat_ws(' ', p.name, p.surname, p.nickname)), lower(v_q)) > 0
        END
  ORDER BY (h.user_id IS NOT NULL) DESC, 2, 3
  LIMIT 50;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_tournament_helper(
  p_tournament_id uuid,
  p_user_id uuid,
  p_allowed boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_t record;
BEGIN
  IF auth.uid() IS NULL
     OR NOT public.qort_caller_manages_tournament(p_tournament_id) THEN
    RAISE EXCEPTION 'Padėjėjus skiria tik turnyro organizatorius' USING ERRCODE = '42501';
  END IF;

  IF p_allowed IS NOT TRUE THEN
    DELETE FROM public.tournament_helpers
    WHERE tournament_id = p_tournament_id AND user_id = p_user_id;
    RETURN;
  END IF;

  SELECT owner_id, COALESCE(NULLIF(btrim(name), ''), 'Turnyras') AS name
  INTO v_t FROM public.tournaments WHERE id = p_tournament_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Turnyras nerastas';
  END IF;
  IF public.qort_tournament_is_closed(p_tournament_id) THEN
    RAISE EXCEPTION 'Turnyras jau baigtas';
  END IF;
  IF p_user_id = v_t.owner_id THEN
    RAISE EXCEPTION 'Turnyro savininkas jau turi visas teises';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p
                 WHERE p.id = p_user_id AND COALESCE(p.is_test_bot, false) = false) THEN
    RAISE EXCEPTION 'Vartotojas nerastas';
  END IF;

  INSERT INTO public.tournament_helpers (tournament_id, user_id, added_by)
  VALUES (p_tournament_id, p_user_id, auth.uid())
  ON CONFLICT DO NOTHING;
  -- Išjungus ir vėl įjungus antro pranešimo nebereikia.
  IF FOUND AND p_user_id <> auth.uid() AND NOT EXISTS (
       SELECT 1 FROM public.user_notifications n
       WHERE n.user_id = p_user_id AND n.type = 'tournament_helper'
         AND n.payload ->> 'tournament_id' = p_tournament_id::text) THEN
    INSERT INTO public.user_notifications (user_id, type, title, body, payload)
    SELECT p_user_id, 'tournament_helper', 'Padėsite vesti turnyrą',
           'Turnyre „' || v_t.name || '“ galite įvesti rezultatus ir skirti mačų laikus.',
           jsonb_build_object('tournament_id', p_tournament_id)
    FROM auth.users u WHERE u.id = p_user_id;
  END IF;
END;
$$;

DROP POLICY IF EXISTS tournaments_select_helper ON public.tournaments;
CREATE POLICY tournaments_select_helper ON public.tournaments
  FOR SELECT TO authenticated
  USING (public.qort_caller_helps_tournament(id));

-- Ką tiksliai leidžiama įterpti, tikrina qort_guard_match_insert().
DROP POLICY IF EXISTS matches_insert_helper ON public.matches;
CREATE POLICY matches_insert_helper ON public.matches
  FOR INSERT TO authenticated
  WITH CHECK (tournament_id IS NOT NULL
              AND public.qort_caller_helps_tournament(tournament_id));

-- Ar tai kito šveicariškos sistemos rato mačas: ankstesnis grupės ratas baigtas,
-- žaidėjai iš tos pačios grupės ir šiame rate dar neturi mačo.
CREATE OR REPLACE FUNCTION public.qort_is_next_swiss_match(n public.matches)
RETURNS boolean
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_stage jsonb := public.qort_match_stage(n.tournament_id, n.stage);
  v_players integer;
  v_set integer;
BEGIN
  IF public.qort_tournament_is_closed(n.tournament_id)
     OR COALESCE(v_stage ->> 'format', '') NOT LIKE '%Swiss%'
     OR n.group_name IS NULL OR COALESCE(n.round, 0) < 2
     OR n.player1_id IS NULL OR n.player1_id IS NOT DISTINCT FROM n.player2_id
     OR n.match_details ->> 'lobby_id' IS NOT NULL
  THEN
    RETURN false;
  END IF;

  -- Laisvas ratas (be varžovo) iškart laimėtas, kitas mačas — nežaistas.
  IF n.player2_id IS NULL THEN
    IF n.status IS DISTINCT FROM 'completed' OR n.winner_id IS DISTINCT FROM n.player1_id
       OR n.match_details ->> 'score_str' IS DISTINCT FROM 'BYE' THEN
      RETURN false;
    END IF;
  ELSIF n.status IS DISTINCT FROM 'pending' OR n.winner_id IS NOT NULL THEN
    RETURN false;
  END IF;

  SELECT count(DISTINCT u.id) INTO v_players
  FROM public.matches m, LATERAL (VALUES (m.player1_id), (m.player2_id)) u(id)
  WHERE m.tournament_id = n.tournament_id AND m.stage = n.stage
    AND m.group_name = n.group_name AND m.round < n.round AND u.id IS NOT NULL;
  v_set := COALESCE(public.qort_try_int(v_stage ->> 'swiss_rounds'), 0);
  -- Ratų skaičius kaip programoje: nurodytas arba kad liktų vienas be pralaimėjimų.
  IF v_set < 1 THEN
    v_set := length(ltrim((GREATEST(v_players - 1, 1))::bit(32)::text, '0'));
  END IF;
  IF n.round > LEAST(v_set, CASE WHEN v_players % 2 = 1 THEN v_players ELSE v_players - 1 END) THEN
    RETURN false;
  END IF;

  RETURN EXISTS (
      SELECT 1 FROM public.matches m
      WHERE m.tournament_id = n.tournament_id AND m.stage = n.stage
        AND m.group_name = n.group_name AND m.round = n.round - 1)
    AND NOT EXISTS (
      SELECT 1 FROM public.matches m
      WHERE m.tournament_id = n.tournament_id AND m.stage = n.stage
        AND m.group_name = n.group_name
        AND ((m.round < n.round AND COALESCE(m.status, '') NOT IN ('completed', 'cancelled'))
             OR m.round > n.round
             OR (m.round = n.round
                 AND (m.player1_id IN (n.player1_id, n.player2_id)
                      OR m.player2_id IN (n.player1_id, n.player2_id)))))
    AND NOT EXISTS (
      SELECT 1 FROM (VALUES (n.player1_id), (n.player2_id)) x(id)
      WHERE x.id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.matches m
        WHERE m.tournament_id = n.tournament_id AND m.stage = n.stage
          AND m.group_name = n.group_name AND m.round < n.round
          AND x.id IN (m.player1_id, m.player2_id)));
END;
$$;

-- Padėjėjas veda rezultatą, laiką ir vietą. Kas su kuo žaidžia, nekeičia:
-- vietos medyje pildosi tik laimėtojais arba atlaisvinamos taisant rezultatą.
CREATE OR REPLACE FUNCTION public.qort_guard_tournament_helper_update(
  p_old public.matches,
  p_new public.matches
)
RETURNS public.matches
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  n public.matches := p_new;
  v_s1 integer := public.qort_try_int(p_new.score_p1);
  v_s2 integer := public.qort_try_int(p_new.score_p2);
  v_old text := COALESCE(p_old.status, 'pending');
  v_new text := COALESCE(p_new.status, 'pending');
  v_changed boolean :=
       p_new.score_p1 IS DISTINCT FROM p_old.score_p1
    OR p_new.score_p2 IS DISTINCT FROM p_old.score_p2
    OR p_new.winner_id IS DISTINCT FROM p_old.winner_id;
  v_done constant text[] := ARRAY['played_waiting', 'disputed', 'completed', 'cancelled'];
  v_later boolean := p_old.group_name IS NULL AND COALESCE(p_old.round, 1) > 1;
  v_keep jsonb;
BEGIN
  IF public.qort_tournament_is_closed(p_old.tournament_id) THEN
    RAISE EXCEPTION 'Turnyras jau baigtas' USING ERRCODE = '42501';
  END IF;

  -- Savo paties mačo rezultatui galioja žaidėjo taisyklės.
  IF (auth.uid() IN (p_old.player1_id, p_old.player2_id)
      OR public.qort_jsonb_has_caller(p_old.match_details -> 'team1_players')
      OR public.qort_jsonb_has_caller(p_old.match_details -> 'team2_players'))
     AND (v_changed OR v_old = ANY (v_done) OR v_new = ANY (v_done))
  THEN
    RETURN public.qort_guard_tournament_player_update(p_old, p_new);
  END IF;

  n.id := p_old.id;
  n.tournament_id := p_old.tournament_id;
  n.division := p_old.division;
  n.stage := p_old.stage;
  n.group_name := p_old.group_name;
  n.round := p_old.round;
  n.match_num := p_old.match_num;
  n.bracket_type := p_old.bracket_type;
  n.created_at := p_old.created_at;
  n.submitter_id := p_old.submitter_id;
  n.submitted_at := p_old.submitted_at;

  IF n.player1_id IS DISTINCT FROM p_old.player1_id AND NOT (
       v_later AND NOT (v_old = ANY (v_done))
       AND (n.player1_id IS NULL
            OR (p_old.player1_id IS NULL AND public.qort_is_bracket_advancer(
                  p_old.tournament_id, p_old.stage, p_old.round, n.player1_id)))) THEN
    RAISE EXCEPTION 'Mačo dalyvius keičia tik turnyro organizatorius' USING ERRCODE = '42501';
  END IF;
  IF n.player2_id IS DISTINCT FROM p_old.player2_id AND NOT (
       v_later AND NOT (v_old = ANY (v_done))
       AND (n.player2_id IS NULL
            OR (p_old.player2_id IS NULL AND public.qort_is_bracket_advancer(
                  p_old.tournament_id, p_old.stage, p_old.round, n.player2_id)))) THEN
    RAISE EXCEPTION 'Mačo dalyvius keičia tik turnyro organizatorius' USING ERRCODE = '42501';
  END IF;

  -- Laisvas ratas ir komandų sudėtys lieka tokie, kokius sudarė programa.
  SELECT COALESCE(jsonb_object_agg(k, p_old.match_details -> k), '{}'::jsonb) INTO v_keep
  FROM unnest(ARRAY['lobby_id', 'team1_players', 'team2_players']) k
  WHERE p_old.match_details ? k;
  IF n.match_details IS NOT NULL OR v_keep <> '{}'::jsonb THEN
    n.match_details := (COALESCE(n.match_details, '{}'::jsonb)
      - ARRAY['lobby_id', 'team1_players', 'team2_players']) || v_keep;
  END IF;

  IF v_new = 'completed' THEN
    IF NOT v_changed AND v_old = 'completed' THEN
      RETURN n;
    END IF;
    IF v_old = 'cancelled' OR n.player1_id IS NULL OR n.player2_id IS NULL
       OR v_s1 IS NULL OR v_s2 IS NULL OR v_s1 < 0 OR v_s2 < 0 THEN
      RAISE EXCEPTION 'Rezultatas neįvestas' USING ERRCODE = '42501';
    END IF;
    IF v_s1 = v_s2 AND NOT public.qort_match_tie_allowed(n) THEN
      RAISE EXCEPTION 'Šiame etape lygiosios negalimos' USING ERRCODE = '42501';
    END IF;
    n.winner_id := CASE WHEN v_s1 > v_s2 THEN n.player1_id
                        WHEN v_s2 > v_s1 THEN n.player2_id END;
    n.completed_at := now();
    RETURN n;
  END IF;

  IF v_changed OR (v_new IS DISTINCT FROM v_old
                   AND (v_old = ANY (v_done) OR v_new = ANY (v_done))) THEN
    RAISE EXCEPTION 'Įvestą rezultatą galima tik patvirtinti arba pataisyti'
      USING ERRCODE = '42501';
  END IF;
  n.dispute_reason := p_old.dispute_reason;
  n.dispute_created_at := p_old.dispute_created_at;
  n.dispute_by_user_id := p_old.dispute_by_user_id;
  n.completed_at := p_old.completed_at;
  RETURN n;
END;
$$;

REVOKE ALL ON FUNCTION public.qort_caller_helps_tournament(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.tournament_role(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_tournament_helpers(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_tournament_helper(uuid, uuid, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.qort_is_next_swiss_match(public.matches) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.qort_guard_tournament_helper_update(public.matches, public.matches) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qort_caller_helps_tournament(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.tournament_role(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_tournament_helpers(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_tournament_helper(uuid, uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.qort_is_next_swiss_match(public.matches) TO authenticated;
GRANT EXECUTE ON FUNCTION public.qort_guard_tournament_helper_update(public.matches, public.matches) TO authenticated;


-- Mačo valdymas: padėjėjas gali, bet pagal siauresnes taisykles.
CREATE OR REPLACE FUNCTION public.qort_caller_controls_match(p_tournament_id uuid, p_player1_id uuid, p_player2_id uuid, p_details jsonb)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT auth.uid() IS NOT NULL AND (
       public.qort_caller_is_admin()
    OR auth.uid() = p_player1_id
    OR auth.uid() = p_player2_id
    OR public.qort_jsonb_has_caller(p_details -> 'team1_players')
    OR public.qort_jsonb_has_caller(p_details -> 'team2_players')
    OR (p_tournament_id IS NOT NULL
        AND public.qort_caller_manages_tournament(p_tournament_id))
    OR (p_details ->> 'lobby_id' IS NULL
        AND public.qort_caller_helps_tournament(p_tournament_id))
    OR public.qort_caller_hosts_lobby(p_details ->> 'lobby_id')
  );
$function$;

CREATE OR REPLACE FUNCTION public.qort_guard_match_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
  v_row public.matches;
  v_when timestamptz;
BEGIN
  IF NOT public.qort_is_client_call() THEN
    RETURN NEW;
  END IF;

  -- Draugiškas mačas: rezultatas tik su varžovo patvirtinimu (adminas — be ribų).
  IF public.qort_is_friendly_match(OLD.tournament_id, OLD.match_details)
     AND NOT public.qort_caller_is_admin()
  THEN
    RETURN public.qort_guard_friendly_match_update(OLD, NEW);
  END IF;

  IF public.qort_caller_controls_match(
       OLD.tournament_id, OLD.player1_id, OLD.player2_id, OLD.match_details)
  THEN
    -- Turnyro mačą žaidėjas keičia tik pagal patvirtinimo taisykles.
    IF OLD.tournament_id IS NOT NULL
       AND (OLD.match_details ->> 'lobby_id') IS NULL
       AND NOT public.qort_caller_is_admin()
       AND NOT COALESCE(public.qort_caller_manages_tournament(OLD.tournament_id), false)
    THEN
      IF public.qort_caller_helps_tournament(OLD.tournament_id) THEN
        RETURN public.qort_guard_tournament_helper_update(OLD, NEW);
      END IF;
      RETURN public.qort_guard_tournament_player_update(OLD, NEW);
    END IF;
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
$function$;

CREATE OR REPLACE FUNCTION public.qort_guard_match_insert()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT public.qort_is_client_call()
     OR public.qort_caller_is_admin()
     OR (NEW.tournament_id IS NOT NULL
         AND public.qort_caller_manages_tournament(NEW.tournament_id))
     OR public.qort_caller_hosts_lobby(NEW.match_details ->> 'lobby_id')
  THEN
    RETURN NEW;
  END IF;

  -- Padėjėjas sudaro tik kitą šveicariškos sistemos ratą, kurį programa kuria
  -- įvedus paskutinį rato rezultatą. Savo iššūkį kuria kaip žaidėjas.
  IF public.qort_caller_helps_tournament(NEW.tournament_id)
     AND NOT (NEW.group_name IS NULL
              AND auth.uid() IN (NEW.player1_id, NEW.player2_id))
  THEN
    IF NOT COALESCE(public.qort_is_next_swiss_match(NEW), false) THEN
      RAISE EXCEPTION 'Mačus sudaro turnyro organizatorius' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;

  -- Žaidėjo sukurtas mačas — tik dar nežaistas.
  IF COALESCE(NEW.status, 'pending') NOT IN ('pending', 'scheduled') THEN
    RAISE EXCEPTION 'Žaidėjas gali sukurti tik nežaistą mačą (status: %)', NEW.status
      USING ERRCODE = '42501';
  END IF;
  IF NEW.winner_id IS NOT NULL THEN
    RAISE EXCEPTION 'Žaidėjas negali sukurti mačo su laimėtoju'
      USING ERRCODE = '42501';
  END IF;

  NEW.completed_at := NULL;
  NEW.submitter_id := NULL;
  NEW.submitted_at := NULL;
  NEW.dispute_reason := NULL;
  NEW.dispute_created_at := NULL;
  NEW.dispute_by_user_id := NULL;
  RETURN NEW;
END;
$function$;

-- Padėjėjas mato ir privataus renginio turnyrą.
CREATE OR REPLACE FUNCTION public.qort_caller_invited(p_event_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM public.event_access a
                 WHERE a.event_id = p_event_id AND a.user_id = auth.uid())
      OR EXISTS (SELECT 1 FROM public.tournaments t
                 JOIN public.tournament_participants p ON p.tournament_id = t.id
                 WHERE t.event_id = p_event_id AND p.user_id = auth.uid())
      OR EXISTS (SELECT 1 FROM public.tournaments t
                 JOIN public.tournament_helpers h ON h.tournament_id = t.id
                 WHERE t.event_id = p_event_id AND h.user_id = auth.uid());
$function$;

-- Apie mačą priminti gali ir padėjėjas, apie mokestį — tik valdytojas.
CREATE OR REPLACE FUNCTION public.send_tournament_reminders(p_tournament_id uuid, p_match_ids uuid[] DEFAULT '{}'::uuid[], p_participant_ids uuid[] DEFAULT '{}'::uuid[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_t record;
  v_total integer;
  v_notified integer;
BEGIN
  IF auth.uid() IS NULL
     OR NOT (public.qort_caller_manages_tournament(p_tournament_id)
             OR (cardinality(COALESCE(p_participant_ids, '{}')) = 0
                 AND public.qort_caller_helps_tournament(p_tournament_id)))
  THEN
    RAISE EXCEPTION 'Priminti gali tik turnyro organizatorius' USING ERRCODE = '42501';
  END IF;

  -- Užraktas, kad du paspaudimai vienu metu neišsiųstų to paties.
  SELECT id, COALESCE(NULLIF(btrim(name), ''), 'Turnyras') AS name, status, finished_at,
         COALESCE(NULLIF(btrim(venue_type), ''), 'Aikštelė') AS venue_type
  INTO v_t FROM public.tournaments WHERE id = p_tournament_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Turnyras nerastas';
  END IF;
  IF v_t.finished_at IS NOT NULL OR v_t.status = 'cancelled' THEN
    RAISE EXCEPTION 'Turnyras jau baigtas';
  END IF;

  WITH msg AS (
    SELECT u.user_id, 'match:' || m.id AS key, m.id AS match_id,
           CASE WHEN m.status = 'played_waiting'
                THEN 'Patvirtinkite rezultatą' ELSE 'Priminimas apie mačą' END AS title,
           'Turnyras „' || v_t.name || '“, varžovas ' ||
           COALESCE((SELECT NULLIF(btrim(o.team_name), '')
                     FROM public.tournament_participants o
                     WHERE o.tournament_id = m.tournament_id AND o.user_id = u.opponent_id
                     LIMIT 1), 'Žaidėjas') || '. ' ||
           CASE
             WHEN m.status = 'played_waiting' THEN
               'Varžovas įvedė rezultatą: patvirtinkite jį arba apskųskite.'
             WHEN m.scheduled_time IS NULL THEN
               'Mačas dar nesužaistas: susitarkite dėl laiko.'
             WHEN m.scheduled_time > now() THEN
               'Mačas ' || to_char(m.scheduled_time AT TIME ZONE 'Europe/Vilnius', 'MM-DD HH24:MI')
               || COALESCE(', ' || NULLIF(concat_ws(', ', NULLIF(btrim(m.location_name), ''),
                                                    v_t.venue_type || ' ' || NULLIF(btrim(m.venue_name), '')), ''), '') || '.'
             ELSE
               'Mačo laikas praėjo: įveskite rezultatą arba susitarkite dėl naujo laiko.'
           END AS body
    FROM public.matches m
    CROSS JOIN LATERAL (VALUES (m.player1_id, m.player2_id),
                               (m.player2_id, m.player1_id)) AS u(user_id, opponent_id)
    WHERE m.tournament_id = p_tournament_id
      AND m.id = ANY (p_match_ids)
      AND m.player1_id IS NOT NULL AND m.player2_id IS NOT NULL
      AND COALESCE(m.status, 'pending') NOT IN ('completed', 'cancelled', 'disputed')
      -- Rezultatą įvedusiam žaidėjui tvirtinti nereikia.
      AND (m.status IS DISTINCT FROM 'played_waiting'
           OR u.user_id::text IS DISTINCT FROM
              COALESCE(m.submitter_id::text, m.match_details ->> 'entered_by'))
    UNION ALL
    SELECT tp.user_id, 'payment', NULL, 'Nesumokėtas starto mokestis',
           'Turnyro „' || v_t.name || '“ starto mokestis dar nesumokėtas. '
           || 'Jei jau sumokėjote, praneškite organizatoriui.'
    FROM public.tournament_participants tp
    WHERE tp.tournament_id = p_tournament_id
      AND tp.id = ANY (p_participant_ids)
      AND tp.payment_status IN ('unpaid', 'pending', 'needs_payment')
  ), target AS (
    SELECT DISTINCT ON (msg.user_id, msg.key) msg.*
    FROM msg JOIN auth.users au ON au.id = msg.user_id
  ), ins AS (
    INSERT INTO public.user_notifications (user_id, type, title, body, payload)
    SELECT t.user_id, 'tournament_reminder', t.title, t.body,
           jsonb_strip_nulls(jsonb_build_object(
             'tournament_id', p_tournament_id, 'match_id', t.match_id, 'key', t.key))
    FROM target t
    WHERE NOT EXISTS (
      SELECT 1 FROM public.user_notifications n
      WHERE n.user_id = t.user_id
        AND n.type = 'tournament_reminder'
        AND n.payload ->> 'tournament_id' = p_tournament_id::text
        AND n.payload ->> 'key' = t.key
        AND n.title = t.title
        AND n.created_at > now() - interval '6 hours')
    RETURNING 1
  )
  SELECT (SELECT count(*) FROM target), (SELECT count(*) FROM ins)
  INTO v_total, v_notified;

  RETURN jsonb_build_object('notified', v_notified, 'skipped', v_total - v_notified);
END;
$function$;

-- Apie ginčą sužino ir padėjėjai, išskyrus paties mačo žaidėjus.
CREATE OR REPLACE FUNCTION public.submit_match_dispute(p_match_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  m public.matches%ROWTYPE;
  t_owner uuid;
  v_name text;
  v_body text;
  v_trimmed text;
  v_friendly boolean;
BEGIN
  v_trimmed := trim(p_reason);
  IF char_length(v_trimmed) < 10 THEN
    RAISE EXCEPTION 'Dispute reason must be at least 10 characters';
  END IF;

  SELECT * INTO m FROM public.matches WHERE id = p_match_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Match not found';
  END IF;

  IF NOT (m.player1_id = auth.uid() OR m.player2_id = auth.uid()) THEN
    RAISE EXCEPTION 'Only match participants can submit a dispute';
  END IF;

  v_friendly := public.qort_is_friendly_match(m.tournament_id, m.match_details);

  IF v_friendly THEN
    -- Ginčyti galima laukiantį patvirtinimo arba neseniai (7 d.) užbaigtą mačą.
    IF NOT (m.status = 'played_waiting'
            OR (m.status = 'completed'
                AND COALESCE(m.completed_at, m.updated_at) > now() - interval '7 days')) THEN
      RAISE EXCEPTION 'Šio mačo rezultato ginčyti nebegalima';
    END IF;
  ELSE
    SELECT owner_id INTO t_owner
    FROM public.tournaments
    WHERE id = m.tournament_id;

    IF t_owner IS NULL THEN
      RAISE EXCEPTION 'Tournament owner not found';
    END IF;

    -- Skųsti galima tik kol laukiama patvirtinimo. Vėliau rezultatas galutinis.
    IF m.status IS DISTINCT FROM 'played_waiting'
       OR now() >= public.qort_match_confirm_deadline(m) THEN
      RAISE EXCEPTION 'Laikas skųsti baigėsi: rezultatas užskaitytas';
    END IF;
    IF public.qort_match_submitter(m) = auth.uid() THEN
      RAISE EXCEPTION 'Savo įvesto rezultato skųsti negalima';
    END IF;
  END IF;

  UPDATE public.matches
  SET
    status = 'disputed',
    dispute_reason = v_trimmed,
    dispute_created_at = now(),
    dispute_by_user_id = auth.uid()
  WHERE id = p_match_id;

  SELECT COALESCE(NULLIF(trim(nickname), ''), NULLIF(trim(name), ''), 'Žaidėjas')
  INTO v_name
  FROM public.profiles
  WHERE id = auth.uid();

  v_body := v_name || ': ' || left(v_trimmed, 60);
  IF char_length(v_trimmed) > 60 THEN
    v_body := v_body || '...';
  END IF;

  IF v_friendly THEN
    INSERT INTO public.user_notifications (user_id, type, title, body, payload)
    SELECT p.id, 'match_dispute', 'Naujas draugiško mačo ginčas', v_body,
           jsonb_build_object('match_id', m.id, 'friendly', true)
    FROM public.profiles p
    WHERE p.is_super_admin = true
       OR p.is_admin = true
       OR lower(COALESCE(p.role, '')) IN ('admin', 'superadmin');
  ELSE
    INSERT INTO public.user_notifications (user_id, type, title, body, payload)
    SELECT r.user_id, 'match_dispute', 'Naujas ginčas turnyre', v_body,
           jsonb_build_object('tournament_id', m.tournament_id, 'match_id', m.id)
    FROM (SELECT t_owner AS user_id
          UNION
          SELECT h.user_id FROM public.tournament_helpers h
          WHERE h.tournament_id = m.tournament_id
            AND h.user_id IS DISTINCT FROM m.player1_id
            AND h.user_id IS DISTINCT FROM m.player2_id) r;
  END IF;
END;
$function$;

COMMIT;
