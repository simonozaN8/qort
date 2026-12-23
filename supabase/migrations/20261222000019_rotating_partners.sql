-- =============================================================================
-- QORT: Besikeičiančios poros
--   Registruojamasi po vieną. Sistema sudaro ketvertus (5–7, kai nesidalija),
--   ketvertas susitaria dėl vieno susitikimo ir sužaidžia kelis trumpus mačus,
--   kiekvieną su kitu porininku. Taškai asmeniniai, lyginamas jų vidurkis.
--   Baigus ratą arba praėjus jo terminui sudaromi nauji ketvertai. Nesužaistas
--   susitikimas rato nestabdo — jį galima sužaisti ir vėliau.
--   Į RP neskaičiuojama: rezultatas priklauso ir nuo porininko.
-- =============================================================================
BEGIN;

-- -----------------------------------------------------------------------------
-- 1. Lentelės. Pasiekiamos tik per žemiau esančias funkcijas.
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.rotation_meetings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tournament_id uuid NOT NULL REFERENCES public.tournaments (id) ON DELETE CASCADE,
  stage text NOT NULL,
  round integer NOT NULL,
  num integer NOT NULL,
  is_final boolean NOT NULL DEFAULT false,
  deadline date,
  status text NOT NULL DEFAULT 'open'
    CHECK (status IN ('open', 'waiting', 'disputed', 'completed', 'cancelled')),
  -- [{"a": [id, id], "b": [id, id], "s": [16, 8] arba null}]
  games jsonb NOT NULL,
  scheduled_time timestamptz,
  -- Laiką sutarė patys žaidėjai (false — skyrė organizatorius).
  agreed boolean NOT NULL DEFAULT false,
  location text,
  proposed_time timestamptz,
  proposed_location text,
  proposed_by uuid,
  submitted_by uuid,
  confirm_until timestamptz,
  dispute_by uuid,
  dispute_reason text,
  completed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tournament_id, stage, round, num)
);
CREATE INDEX IF NOT EXISTS idx_rotation_meetings_open
  ON public.rotation_meetings (scheduled_time) WHERE status IN ('open', 'waiting');

CREATE TABLE IF NOT EXISTS public.rotation_players (
  meeting_id uuid NOT NULL REFERENCES public.rotation_meetings (id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
  seat integer NOT NULL,
  accepts boolean,
  confirmed boolean NOT NULL DEFAULT false,
  cancels integer NOT NULL DEFAULT 0,
  -- Apie kurį organizatoriaus skirtą laiką jau pranešta, kad netinka.
  reported_time timestamptz,
  PRIMARY KEY (meeting_id, user_id)
);
CREATE INDEX IF NOT EXISTS idx_rotation_players_user ON public.rotation_players (user_id);

ALTER TABLE public.rotation_meetings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rotation_players ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.rotation_meetings, public.rotation_players FROM PUBLIC, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. Ketvertų sudarymas
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_is_rotation_stage(p_stage jsonb)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path = public
AS $$ SELECT COALESCE(p_stage ->> 'format', '') LIKE '%Rotating%'; $$;

-- Etapo skaičius su numatyta reikšme ir ribomis.
CREATE OR REPLACE FUNCTION public.qort_rotation_setting(p_stage jsonb, p_key text)
RETURNS integer LANGUAGE sql STABLE SET search_path = public
AS $$
  SELECT CASE p_key
    WHEN 'rounds' THEN LEAST(GREATEST(COALESCE(public.qort_try_int(p_stage ->> 'rotation_rounds'), 3), 1), 20)
    WHEN 'days' THEN LEAST(GREATEST(COALESCE(public.qort_try_int(p_stage ->> 'rotation_days'), 7), 1), 90)
    WHEN 'min_games' THEN LEAST(GREATEST(COALESCE(public.qort_try_int(p_stage ->> 'rotation_min_games'), 3), 1), 60)
  END;
$$;

-- Mačai grupėje: nė viena pora nesikartoja, visi žaidžia vienodai (3 arba 4).
CREATE OR REPLACE FUNCTION public.qort_rotation_games(p uuid[])
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path = public
AS $$
DECLARE
  n integer := cardinality(p);
  v jsonb := '[]'::jsonb;
  g integer[];
  i integer;
BEGIN
  FOR i IN 0 .. (CASE n WHEN 4 THEN 2 ELSE n - 1 END) LOOP
    g := CASE n
      WHEN 4 THEN CASE i WHEN 0 THEN ARRAY[0,1,2,3] WHEN 1 THEN ARRAY[0,2,1,3] ELSE ARRAY[0,3,1,2] END
      WHEN 5 THEN ARRAY[i+1, i+4, i+2, i+3]
      WHEN 6 THEN ARRAY[i, i+1, i+2, i+4]
      WHEN 7 THEN ARRAY[i, i+1, i+3, i+5]
    END;
    IF g IS NULL THEN
      RAISE EXCEPTION 'Grupėje turi būti nuo 4 iki 7 žaidėjų';
    END IF;
    v := v || jsonb_build_object(
      'a', jsonb_build_array(p[g[1] % n + 1], p[g[2] % n + 1]),
      'b', jsonb_build_array(p[g[3] % n + 1], p[g[4] % n + 1]),
      's', NULL);
  END LOOP;
  RETURN v;
END;
$$;

-- Kas žaidžia etape: vėliau prisijungę patenka į kitą ratą, traumuoti — ne.
CREATE OR REPLACE FUNCTION public.qort_rotation_pool(p_tournament_id uuid, p_stage text)
RETURNS uuid[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  WITH t AS (
    SELECT COALESCE(NULLIF(public.qort_match_stage(x.id, p_stage) ->> 'division', ''), 'Visi') AS division,
           (CASE WHEN jsonb_typeof(to_jsonb(x.divisions)) = 'array'
                 THEN jsonb_array_length(to_jsonb(x.divisions)) ELSE 0 END) < 2 AS single
    FROM public.tournaments x WHERE x.id = p_tournament_id
  )
  SELECT COALESCE(array_agg(DISTINCT p.user_id), '{}')
  FROM public.tournament_participants p, t
  WHERE p.tournament_id = p_tournament_id AND p.user_id IS NOT NULL
    AND NOT COALESCE(p.is_injured, false)
    AND (t.division = 'Visi' OR p.division = t.division
         OR (t.single AND COALESCE(p.division, '') = ''));
$$;

-- Asmeninė lentelė. Finalo ketverto vietas lemia finalas, kitų — visi mačai.
-- Sužaidę mažiau, nei reikalauja organizatorius, stovi žemiau.
CREATE OR REPLACE FUNCTION public.qort_rotation_table(p_tournament_id uuid, p_stage text)
RETURNS TABLE (user_id uuid, games integer, wins integer, points integer, against integer,
               average numeric, enough boolean, place integer)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  WITH played AS (
    SELECT u.id::uuid AS uid, m.is_final,
           (g -> 's' ->> CASE x.side WHEN 'a' THEN 0 ELSE 1 END)::integer AS own,
           (g -> 's' ->> CASE x.side WHEN 'a' THEN 1 ELSE 0 END)::integer AS other
    FROM public.rotation_meetings m
    CROSS JOIN LATERAL jsonb_array_elements(m.games) g
    CROSS JOIN (VALUES ('a'), ('b')) x(side)
    CROSS JOIN LATERAL jsonb_array_elements_text(g -> x.side) u(id)
    WHERE m.tournament_id = p_tournament_id AND m.stage = p_stage
      AND m.status = 'completed' AND jsonb_typeof(g -> 's') = 'array'
  ), s AS (
    SELECT uid, count(*)::integer AS games, (count(*) FILTER (WHERE own > other))::integer AS wins,
           sum(own)::integer AS points, sum(other)::integer AS against,
           avg(own) AS average, avg(own - other) AS diff,
           count(*) >= public.qort_rotation_setting(
             public.qort_match_stage(p_tournament_id, p_stage), 'min_games') AS enough,
           avg(own) FILTER (WHERE is_final) AS f_avg, avg(own - other) FILTER (WHERE is_final) AS f_diff
    FROM played GROUP BY uid
  )
  SELECT s.uid, s.games, s.wins, s.points, s.against, round(s.average, 2), s.enough,
         (rank() OVER (ORDER BY s.f_avg IS NULL, s.f_avg DESC, s.f_diff DESC, s.enough DESC,
                       s.average DESC, s.diff DESC, s.wins::numeric / s.games DESC))::integer
  FROM s;
$$;

CREATE OR REPLACE FUNCTION public.qort_rotation_notify(
  p_users uuid[], p_type text, p_title text, p_body text, m public.rotation_meetings)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$
  INSERT INTO public.user_notifications (user_id, type, title, body, payload)
  SELECT u.id, p_type, p_title,
         COALESCE((SELECT 'Turnyras „' || t.name || '“. ' FROM public.tournaments t
                   WHERE t.id = m.tournament_id), '') || p_body,
         jsonb_build_object('tournament_id', m.tournament_id, 'meeting_id', m.id)
  FROM (SELECT DISTINCT unnest(p_users) AS id) x JOIN auth.users u USING (id);
$$;

CREATE OR REPLACE FUNCTION public.qort_rotation_others(p_meeting uuid, p_except uuid)
RETURNS uuid[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT COALESCE(array_agg(p.user_id), '{}') FROM public.rotation_players p
  WHERE p.meeting_id = p_meeting AND p.user_id IS DISTINCT FROM p_except;
$$;

-- Rato ketvertai. Kartu suvedami kuo mažiau susitikę; paskutiniame rate, jei jis
-- finalinis, — pagal lentelę.
CREATE OR REPLACE FUNCTION public.qort_rotation_draw(p_tournament_id uuid, p_stage text, p_round integer)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_stage jsonb := public.qort_match_stage(p_tournament_id, p_stage);
  v_pool uuid[] := public.qort_rotation_pool(p_tournament_id, p_stage);
  n integer := cardinality(v_pool);
  v_final boolean := COALESCE(v_stage ->> 'rotation_final', 'true') = 'true'
                     AND p_round > 1 AND n >= 8
                     AND p_round = public.qort_rotation_setting(v_stage, 'rounds');
  v_rest integer := CASE WHEN v_final THEN n - 4 ELSE n END;
  v_groups integer := v_rest / 4;
  v_sizes integer[];
  v_met integer[];
  v_perm integer[];
  v_used boolean[];
  v_order integer[];
  v_best integer[];
  v_cost integer;
  v_best_cost integer;
  v_group integer[];
  v_pick integer;
  v_pick_cost integer;
  c integer;
  i integer; j integer; k integer; s integer; q integer;
  v_at integer := 0;
  v_ids uuid[];
  v_deadline date := (now() AT TIME ZONE 'Europe/Vilnius')::date
                     + public.qort_rotation_setting(v_stage, 'days');
  m public.rotation_meetings;
  r record;
BEGIN
  IF n < 4 THEN
    RETURN 0;
  END IF;
  SELECT array_agg(v_rest / v_groups + CASE WHEN x <= v_rest % v_groups THEN 1 ELSE 0 END ORDER BY x)
  INTO v_sizes FROM generate_series(1, v_groups) x;

  IF v_final THEN
    v_sizes := 4 || v_sizes;
    SELECT array_agg(p.id ORDER BY t.place NULLS LAST, p.id) INTO v_pool
    FROM unnest(v_pool) p(id)
    LEFT JOIN public.qort_rotation_table(p_tournament_id, p_stage) t ON t.user_id = p.id;
    v_best := ARRAY(SELECT generate_series(1, n));
  ELSE
    v_met := array_fill(0, ARRAY[n * n]);
    FOR r IN
      SELECT array_position(v_pool, a.user_id) AS x, array_position(v_pool, b.user_id) AS y, count(*)::integer AS times
      FROM public.rotation_meetings mt
      JOIN public.rotation_players a ON a.meeting_id = mt.id
      JOIN public.rotation_players b ON b.meeting_id = mt.id AND b.user_id <> a.user_id
      WHERE mt.tournament_id = p_tournament_id AND mt.stage = p_stage
      GROUP BY 1, 2
    LOOP
      IF r.x IS NOT NULL AND r.y IS NOT NULL THEN
        v_met[(r.x - 1) * n + r.y] := r.times;
      END IF;
    END LOOP;

    FOR i IN 1 .. GREATEST(5, LEAST(40, 4000 / n)) LOOP
      v_perm := ARRAY(SELECT x FROM generate_series(1, n) x ORDER BY random());
      v_used := array_fill(false, ARRAY[n]);
      v_order := '{}';
      v_cost := 0;
      FOREACH s IN ARRAY v_sizes LOOP
        v_group := '{}';
        FOR j IN 1 .. s LOOP
          v_pick := NULL;
          FOREACH k IN ARRAY v_perm LOOP
            CONTINUE WHEN v_used[k];
            c := 0;
            FOREACH q IN ARRAY v_group LOOP
              c := c + v_met[(k - 1) * n + q];
            END LOOP;
            IF v_pick IS NULL OR c < v_pick_cost THEN
              v_pick := k;
              v_pick_cost := c;
              EXIT WHEN c = 0;
            END IF;
          END LOOP;
          v_used[v_pick] := true;
          v_group := v_group || v_pick;
          v_cost := v_cost + v_pick_cost;
        END LOOP;
        v_order := v_order || v_group;
      END LOOP;
      IF v_best IS NULL OR v_cost < v_best_cost THEN
        v_best := v_order;
        v_best_cost := v_cost;
      END IF;
      EXIT WHEN v_best_cost = 0;
    END LOOP;
  END IF;

  FOR i IN 1 .. cardinality(v_sizes) LOOP
    SELECT array_agg(v_pool[v_best[x]] ORDER BY x) INTO v_ids
    FROM generate_series(v_at + 1, v_at + v_sizes[i]) x;
    v_at := v_at + v_sizes[i];
    INSERT INTO public.rotation_meetings (tournament_id, stage, round, num, is_final, deadline, games)
    VALUES (p_tournament_id, p_stage, p_round, i, v_final AND i = 1, v_deadline,
            public.qort_rotation_games(v_ids))
    RETURNING * INTO m;
    INSERT INTO public.rotation_players (meeting_id, user_id, seat)
    SELECT m.id, x.id, x.ord FROM unnest(v_ids) WITH ORDINALITY x(id, ord);
    PERFORM public.qort_rotation_notify(ARRAY[x.id], 'rotation_round',
      CASE WHEN m.is_final THEN 'Patekote į finalą' ELSE p_round || ' ratas: jūsų grupė' END,
      'Žaidžiate su: ' || (SELECT string_agg(public.qort_match_side_name(p_tournament_id, o.id), ', ')
                           FROM unnest(v_ids) o(id) WHERE o.id <> x.id)
        || CASE WHEN COALESCE(v_stage ->> 'scheduling_type', '') LIKE 'Organizatorius%'
             THEN '. Laiką skirs organizatorius.'
             ELSE '. Susitarkite dėl laiko ir sužaiskite iki ' || to_char(v_deadline, 'MM-DD') || '.' END, m)
    FROM unnest(v_ids) x(id);
  END LOOP;
  RETURN cardinality(v_sizes);
END;
$$;

-- Kitas ratas, kai dabartinis baigtas arba praėjo jo terminas.
CREATE OR REPLACE FUNCTION public.qort_rotation_advance(p_tournament_id uuid, p_stage text, p_force boolean)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_round integer;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('rotation:' || p_tournament_id || p_stage, 0));
  SELECT max(m.round) INTO v_round FROM public.rotation_meetings m
  WHERE m.tournament_id = p_tournament_id AND m.stage = p_stage;
  IF v_round IS NULL OR public.qort_tournament_is_closed(p_tournament_id)
     OR v_round >= public.qort_rotation_setting(
          public.qort_match_stage(p_tournament_id, p_stage), 'rounds') THEN
    RETURN false;
  END IF;
  IF NOT p_force AND EXISTS (
    SELECT 1 FROM public.rotation_meetings m
    WHERE m.tournament_id = p_tournament_id AND m.stage = p_stage AND m.round = v_round
      AND (m.status = 'waiting'
           OR (m.status IN ('open', 'disputed')
               AND m.deadline >= (now() AT TIME ZONE 'Europe/Vilnius')::date))) THEN
    RETURN false;
  END IF;
  RETURN public.qort_rotation_draw(p_tournament_id, p_stage, v_round + 1) > 0;
END;
$$;

-- p_replace — organizatorius patvirtino, kad įvesti rezultatai dings.
CREATE OR REPLACE FUNCTION public.rotation_start(p_tournament_id uuid, p_stage text, p_replace boolean)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_count integer;
BEGIN
  IF NOT COALESCE(public.qort_caller_manages_tournament(p_tournament_id), false) THEN
    RAISE EXCEPTION 'Mačus sudaryti gali tik organizatorius' USING ERRCODE = '42501';
  END IF;
  IF public.qort_tournament_is_closed(p_tournament_id) THEN
    RAISE EXCEPTION 'Turnyras jau baigtas';
  END IF;
  IF NOT public.qort_is_rotation_stage(public.qort_match_stage(p_tournament_id, p_stage)) THEN
    RAISE EXCEPTION 'Šiame etape poros nesikeičia';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('rotation:' || p_tournament_id || p_stage, 0));
  IF NOT COALESCE(p_replace, false) AND EXISTS (
    SELECT 1 FROM public.rotation_meetings m
    WHERE m.tournament_id = p_tournament_id AND m.stage = p_stage
      AND (m.round > 1 OR m.status <> 'open')) THEN
    RAISE EXCEPTION 'Jau yra įvestų rezultatų. Peržiūrėkite iš naujo';
  END IF;
  UPDATE public.user_notifications n SET read_at = now()
  WHERE n.read_at IS NULL AND n.type LIKE 'rotation%'
    AND n.payload ->> 'tournament_id' = p_tournament_id::text
    AND EXISTS (SELECT 1 FROM public.rotation_meetings m
                WHERE m.id::text = n.payload ->> 'meeting_id' AND m.stage = p_stage);
  DELETE FROM public.rotation_meetings m
  WHERE m.tournament_id = p_tournament_id AND m.stage = p_stage;
  v_count := public.qort_rotation_draw(p_tournament_id, p_stage, 1);
  IF v_count = 0 THEN
    RAISE EXCEPTION 'Reikia bent 4 dalyvių';
  END IF;
  RETURN v_count;
END;
$$;

-- Išvalo visą turnyrą, kai organizatorius pradeda iš naujo.
CREATE OR REPLACE FUNCTION public.rotation_reset(p_tournament_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF NOT COALESCE(public.qort_caller_manages_tournament(p_tournament_id), false) THEN
    RAISE EXCEPTION 'Išvalyti gali tik organizatorius' USING ERRCODE = '42501';
  END IF;
  IF public.qort_tournament_is_closed(p_tournament_id) THEN
    RAISE EXCEPTION 'Turnyras jau baigtas';
  END IF;
  DELETE FROM public.rotation_meetings WHERE tournament_id = p_tournament_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.rotation_next_round(p_tournament_id uuid, p_stage text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF NOT COALESCE(public.qort_caller_manages_tournament(p_tournament_id), false) THEN
    RAISE EXCEPTION 'Kitą ratą pradėti gali tik organizatorius' USING ERRCODE = '42501';
  END IF;
  RETURN public.qort_rotation_advance(p_tournament_id, p_stage, true);
END;
$$;

-- -----------------------------------------------------------------------------
-- 3. Laiko derinimas: laikas galioja, kai tinka visiems
-- -----------------------------------------------------------------------------
-- Suderintas susitikimas užima laiką taip pat kaip mačas.
CREATE OR REPLACE FUNCTION public.qort_player_busy(p_user_id uuid, p_when timestamptz, p_except uuid)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.matches m
    WHERE p_user_id IN (m.player1_id, m.player2_id)
      AND m.id IS DISTINCT FROM p_except
      AND m.status IN ('pending', 'scheduled', 'active')
      AND COALESCE(m.scheduled_time, m.match_date) > p_when - interval '1 hour'
      AND COALESCE(m.scheduled_time, m.match_date) < p_when + interval '1 hour')
  OR EXISTS (
    SELECT 1 FROM public.rotation_players p
    JOIN public.rotation_meetings r ON r.id = p.meeting_id
    WHERE p.user_id = p_user_id AND r.id IS DISTINCT FROM p_except AND r.status = 'open'
      AND r.scheduled_time > p_when - interval '1 hour'
      AND r.scheduled_time < p_when + interval '1 hour');
$$;

-- Užrakina susitikimą ir patikrina, kad kvietėjas jame žaidžia.
CREATE OR REPLACE FUNCTION public.qort_rotation_mine(p_meeting uuid)
RETURNS public.rotation_meetings LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  m public.rotation_meetings;
BEGIN
  SELECT * INTO m FROM public.rotation_meetings WHERE id = p_meeting FOR UPDATE;
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.rotation_players p WHERE p.meeting_id = m.id AND p.user_id = auth.uid()) THEN
    RAISE EXCEPTION 'Šioje grupėje jūs nežaidžiate' USING ERRCODE = '42501';
  END IF;
  IF public.qort_tournament_is_closed(m.tournament_id) THEN
    RAISE EXCEPTION 'Turnyras jau baigtas';
  END IF;
  RETURN m;
END;
$$;

-- Siūlymas nebegalioja: atsakymai ir jo pranešimai panaikinami.
CREATE OR REPLACE FUNCTION public.qort_rotation_close_proposal(p_meeting uuid)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$
  UPDATE public.rotation_meetings
  SET proposed_time = NULL, proposed_location = NULL, proposed_by = NULL WHERE id = p_meeting;
  UPDATE public.rotation_players SET accepts = NULL WHERE meeting_id = p_meeting;
  UPDATE public.user_notifications SET read_at = now()
  WHERE type = 'rotation_invite' AND read_at IS NULL AND payload ->> 'meeting_id' = p_meeting::text;
$$;

CREATE OR REPLACE FUNCTION public.qort_rotation_xp(p_user_id uuid, p_action text, m public.rotation_meetings)
RETURNS integer LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$
  SELECT CASE WHEN public.qort_ledger_has(p_user_id, p_action, m.id) THEN 0
    ELSE public.qort_grant_xp(p_user_id, p_action, m.id, 'rotation_meeting',
                              jsonb_build_object('tournament_id', m.tournament_id)) END;
$$;

CREATE OR REPLACE FUNCTION public.rotation_propose(p_meeting uuid, p_when timestamptz, p_location text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_location text := left(btrim(COALESCE(p_location, '')), 120);
  v_name text;
  m public.rotation_meetings := public.qort_rotation_mine(p_meeting);
BEGIN
  IF m.status <> 'open' THEN
    RAISE EXCEPTION 'Rezultatas jau įvestas';
  END IF;
  IF COALESCE(public.qort_match_stage(m.tournament_id, m.stage) ->> 'scheduling_type', '')
       LIKE 'Organizatorius%' OR (m.scheduled_time IS NOT NULL AND NOT m.agreed) THEN
    RAISE EXCEPTION 'Laiką skiria organizatorius';
  END IF;
  IF p_when IS NULL OR p_when <= now() THEN
    RAISE EXCEPTION 'Pasirinkite laiką ateityje';
  END IF;
  IF v_location = '' THEN
    RAISE EXCEPTION 'Nurodykite aikštelę';
  END IF;
  IF m.deadline >= (now() AT TIME ZONE 'Europe/Vilnius')::date
     AND (p_when AT TIME ZONE 'Europe/Vilnius')::date > m.deadline THEN
    RAISE EXCEPTION 'Sužaisti reikia iki %', to_char(m.deadline, 'MM-DD');
  END IF;
  IF public.qort_player_busy(v_uid, p_when, m.id) THEN
    RAISE EXCEPTION 'Tuo metu jau turite suderintą mačą';
  END IF;

  PERFORM public.qort_rotation_close_proposal(m.id);
  UPDATE public.rotation_meetings
  SET proposed_time = p_when, proposed_location = v_location, proposed_by = v_uid WHERE id = m.id;
  UPDATE public.rotation_players SET accepts = true WHERE meeting_id = m.id AND user_id = v_uid;
  v_name := public.qort_match_side_name(m.tournament_id, v_uid);
  PERFORM public.qort_rotation_notify(public.qort_rotation_others(m.id, v_uid), 'rotation_invite',
    CASE WHEN m.scheduled_time IS NULL THEN 'Ar tinka laikas?' ELSE 'Siūlo perkelti susitikimą' END,
    v_name || ' siūlo žaisti ' || public.qort_time_label(p_when) || ', ' || v_location
      || CASE WHEN m.scheduled_time > now()
           THEN '. Kol visi nesutiko, galioja ' || public.qort_time_label(m.scheduled_time) || '.'
           ELSE '. Laikas galios, kai tiks visiems.' END, m);
  RETURN jsonb_build_object('sent', 1, 'xp', public.qort_rotation_xp(v_uid, 'match_invite_sent', m));
END;
$$;

-- p_when — laikas, kurį žmogus matė.
CREATE OR REPLACE FUNCTION public.rotation_answer(p_meeting uuid, p_accept boolean, p_when timestamptz)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_label text;
  v_left integer;
  v_xp integer := 0;
  v_got integer;
  r uuid;
  m public.rotation_meetings;
BEGIN
  -- Tų pačių žmonių atsakymai tvarkomi paeiliui, kad laikas neatitektų dviem.
  PERFORM pg_advisory_xact_lock(hashtextextended('invite:' || x.user_id, 0))
  FROM (SELECT user_id FROM public.rotation_players WHERE meeting_id = p_meeting ORDER BY 1) x;
  m := public.qort_rotation_mine(p_meeting);
  IF p_accept IS NULL OR m.status <> 'open' OR m.proposed_time IS NULL
     OR m.proposed_time IS DISTINCT FROM p_when
     OR (m.scheduled_time IS NOT NULL AND NOT m.agreed) THEN
    RAISE EXCEPTION 'Siūlymas nebegalioja';
  END IF;
  IF m.proposed_by = v_uid THEN
    RAISE EXCEPTION 'Tai jūsų pačių siūlymas';
  END IF;
  IF p_accept AND m.proposed_time <= now() THEN
    RAISE EXCEPTION 'Pasiūlytas laikas jau praėjo';
  END IF;
  v_label := public.qort_time_label(m.proposed_time) || ', ' || m.proposed_location;

  IF NOT p_accept THEN
    PERFORM public.qort_rotation_close_proposal(m.id);
    PERFORM public.qort_rotation_notify(public.qort_rotation_others(m.id, v_uid), 'rotation_answer',
      'Laikas netinka',
      public.qort_match_side_name(m.tournament_id, v_uid) || ' negali ' || v_label
        || CASE WHEN m.scheduled_time > now()
             THEN '. Lieka ' || public.qort_time_label(m.scheduled_time) || '.'
             ELSE '. Pasiūlykite kitą laiką.' END, m);
    RETURN jsonb_build_object('state', 'rejected', 'xp', 0);
  END IF;

  IF public.qort_player_busy(v_uid, m.proposed_time, m.id) THEN
    RAISE EXCEPTION 'Tuo metu jau turite kitą suderintą mačą';
  END IF;
  UPDATE public.rotation_players SET accepts = true WHERE meeting_id = m.id AND user_id = v_uid;
  UPDATE public.user_notifications SET read_at = now()
  WHERE user_id = v_uid AND type = 'rotation_invite' AND read_at IS NULL
    AND payload ->> 'meeting_id' = m.id::text;
  SELECT count(*) INTO v_left FROM public.rotation_players
  WHERE meeting_id = m.id AND accepts IS DISTINCT FROM true;
  IF v_left > 0 THEN
    RETURN jsonb_build_object('state', 'waiting', 'xp', 0);
  END IF;

  FOR r IN SELECT user_id FROM public.rotation_players WHERE meeting_id = m.id LOOP
    IF public.qort_player_busy(r, m.proposed_time, m.id) THEN
      RAISE EXCEPTION '% tuo metu jau žaidžia kitur. Pasiūlykite kitą laiką.',
        public.qort_match_side_name(m.tournament_id, r);
    END IF;
  END LOOP;
  UPDATE public.rotation_meetings
  SET scheduled_time = m.proposed_time, location = m.proposed_location, agreed = true WHERE id = m.id;
  PERFORM public.qort_rotation_close_proposal(m.id);
  PERFORM public.qort_rotation_notify(public.qort_rotation_others(m.id, v_uid), 'rotation_answer',
    CASE WHEN m.scheduled_time IS NULL THEN 'Laikas suderintas' ELSE 'Susitikimas perkeltas' END,
    'Tinka visiems: ' || v_label || '.', m);
  FOR r IN SELECT user_id FROM public.rotation_players
           WHERE meeting_id = m.id AND user_id <> m.proposed_by LOOP
    v_got := public.qort_rotation_xp(r, 'match_invite_accepted', m);
    IF r = v_uid THEN v_xp := v_got; END IF;
  END LOOP;
  RETURN jsonb_build_object('state', 'accepted', 'xp', v_xp);
END;
$$;

CREATE OR REPLACE FUNCTION public.rotation_cancel(p_meeting uuid, p_reason text, p_when timestamptz)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_name text;
  v_owner uuid;
  v_text text;
  v_me public.rotation_players;
  v_why text := CASE p_reason
    WHEN 'illness' THEN 'liga' WHEN 'travel' THEN 'kelionė' WHEN 'family' THEN 'šeimos aplinkybės'
    WHEN 'other' THEN 'kita priežastis' WHEN 'not_played' THEN 'susitikimas neįvyko' END;
  m public.rotation_meetings := public.qort_rotation_mine(p_meeting);
BEGIN
  IF v_why IS NULL THEN
    RAISE EXCEPTION 'Nurodykite priežastį';
  END IF;
  IF m.status <> 'open' THEN
    RAISE EXCEPTION 'Rezultatas jau įvestas';
  END IF;
  IF m.scheduled_time IS NULL OR m.scheduled_time IS DISTINCT FROM p_when THEN
    RAISE EXCEPTION 'Laikas jau pakeistas. Atnaujinkite ekraną.';
  END IF;
  IF (p_reason = 'not_played') <> (m.scheduled_time <= now()) THEN
    RAISE EXCEPTION '%', CASE WHEN m.scheduled_time <= now()
      THEN 'Laikas jau praėjo' ELSE 'Laikas dar neatėjo' END;
  END IF;
  SELECT * INTO v_me FROM public.rotation_players WHERE meeting_id = m.id AND user_id = v_uid;
  SELECT t.owner_id INTO v_owner FROM public.tournaments t WHERE t.id = m.tournament_id;
  v_name := public.qort_match_side_name(m.tournament_id, v_uid);
  v_text := CASE p_reason
    WHEN 'not_played' THEN v_name || ' pranešė, kad susitikimas '
      || public.qort_time_label(m.scheduled_time) || ' neįvyko.'
    ELSE v_name || ' negali žaisti ' || public.qort_time_label(m.scheduled_time)
      || ' (' || v_why || ').' END;

  IF NOT m.agreed THEN
    IF v_me.reported_time = m.scheduled_time THEN
      RAISE EXCEPTION 'Organizatoriui jau pranešta';
    END IF;
    UPDATE public.rotation_players SET reported_time = m.scheduled_time
    WHERE meeting_id = m.id AND user_id = v_uid;
    PERFORM public.qort_rotation_notify(ARRAY[v_owner], 'match_absence', 'Dalyvis negali žaisti',
      v_text || ' Paskirkite kitą laiką arba pakeiskite žaidėją.', m);
    RETURN jsonb_build_object('state', 'reported');
  END IF;

  IF p_reason <> 'not_played' THEN
    IF v_me.cancels >= 2 THEN
      RAISE EXCEPTION 'Jau atšaukėte 2 kartus. Pasiūlykite kitą laiką arba kreipkitės į organizatorių.';
    END IF;
    UPDATE public.rotation_players SET cancels = cancels + 1
    WHERE meeting_id = m.id AND user_id = v_uid;
  END IF;
  UPDATE public.rotation_meetings
  SET scheduled_time = NULL, location = NULL, agreed = false WHERE id = m.id;
  PERFORM public.qort_rotation_close_proposal(m.id);
  PERFORM public.qort_rotation_notify(public.qort_rotation_others(m.id, v_uid), 'match_cancelled',
    CASE p_reason WHEN 'not_played' THEN 'Susitikimas neįvyko' ELSE 'Susitikimas atšauktas' END,
    v_text || ' Suderinkite naują laiką'
      || CASE WHEN m.deadline >= (now() AT TIME ZONE 'Europe/Vilnius')::date
           THEN ' iki ' || to_char(m.deadline, 'MM-DD') ELSE '' END || '.', m);
  IF v_owner IS NOT NULL AND m.scheduled_time < now() + interval '24 hours'
     AND NOT EXISTS (SELECT 1 FROM public.rotation_players p
                     WHERE p.meeting_id = m.id AND p.user_id = v_owner) THEN
    PERFORM public.qort_rotation_notify(ARRAY[v_owner], 'match_absence',
      'Susitikimas atšauktas', v_text || ' Naują laiką žaidėjai derinasi patys.', m);
  END IF;
  RETURN jsonb_build_object('state', 'cancelled');
END;
$$;

-- -----------------------------------------------------------------------------
-- 4. Rezultatas: įveda vienas, patvirtina kiti arba suėjęs laikas
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_rotation_complete(p_meeting uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  m public.rotation_meetings;
BEGIN
  UPDATE public.rotation_meetings
  SET status = 'completed', completed_at = now(), confirm_until = NULL,
      dispute_by = NULL, dispute_reason = NULL
  WHERE id = p_meeting RETURNING * INTO m;
  PERFORM public.qort_rotation_close_proposal(m.id);
  UPDATE public.user_notifications SET read_at = now()
  WHERE type = 'rotation_confirm' AND read_at IS NULL AND payload ->> 'meeting_id' = m.id::text;
  PERFORM public.qort_rotation_advance(m.tournament_id, m.stage, false);
END;
$$;

-- p_scores: po vieną [16, 8] kiekvienam mačui; null — mačas nesužaistas.
CREATE OR REPLACE FUNCTION public.rotation_submit(p_meeting uuid, p_scores jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  m public.rotation_meetings;
  v_stage jsonb;
  v_member boolean;
  v_control boolean;
  v_games jsonb := '[]'::jsonb;
  v_score jsonb;
  v_played integer := 0;
  i integer;
BEGIN
  SELECT * INTO m FROM public.rotation_meetings WHERE id = p_meeting FOR UPDATE;
  v_member := EXISTS (SELECT 1 FROM public.rotation_players p
                      WHERE p.meeting_id = m.id AND p.user_id = v_uid);
  -- Padėjėjas savo paties rezultatą veda kaip žaidėjas.
  v_control := COALESCE(public.qort_caller_manages_tournament(m.tournament_id), false)
    OR (NOT v_member AND COALESCE(public.qort_caller_helps_tournament(m.tournament_id), false));
  IF v_uid IS NULL OR m.id IS NULL OR NOT (v_member OR v_control) THEN
    RAISE EXCEPTION 'Rezultatą įveda grupės žaidėjai arba organizatorius' USING ERRCODE = '42501';
  END IF;
  IF public.qort_tournament_is_closed(m.tournament_id) THEN
    RAISE EXCEPTION 'Turnyras jau baigtas';
  END IF;
  v_stage := public.qort_match_stage(m.tournament_id, m.stage);
  IF NOT v_control THEN
    IF COALESCE(v_stage ->> 'scheduling_type', '') LIKE 'Organizatorius%' THEN
      RAISE EXCEPTION 'Šiame etape rezultatą įveda organizatorius' USING ERRCODE = '42501';
    END IF;
    IF m.status <> 'open' THEN
      RAISE EXCEPTION 'Rezultatas jau įvestas';
    END IF;
  END IF;

  IF jsonb_typeof(p_scores) IS DISTINCT FROM 'array'
     OR jsonb_array_length(p_scores) <> jsonb_array_length(m.games) THEN
    RAISE EXCEPTION 'Rezultatas neįvestas';
  END IF;
  FOR i IN 0 .. jsonb_array_length(m.games) - 1 LOOP
    v_score := p_scores -> i;
    IF jsonb_typeof(v_score) = 'null' THEN
      v_score := NULL;
    ELSIF jsonb_typeof(v_score) IS DISTINCT FROM 'array' OR jsonb_array_length(v_score) <> 2
       OR (v_score ->> 0) !~ '^\d{1,2}$' OR (v_score ->> 1) !~ '^\d{1,2}$' THEN
      RAISE EXCEPTION 'Taškai turi būti skaičiai nuo 0 iki 99';
    ELSE
      v_score := jsonb_build_array((v_score ->> 0)::integer, (v_score ->> 1)::integer);
      IF v_score = '[0, 0]'::jsonb THEN
        RAISE EXCEPTION 'Nesužaistą mačą palikite tuščią';
      END IF;
      v_played := v_played + 1;
    END IF;
    v_games := v_games || jsonb_set(m.games -> i, '{s}', COALESCE(v_score, 'null'::jsonb));
  END LOOP;
  IF v_played = 0 THEN
    RAISE EXCEPTION 'Įveskite bent vieno mačo rezultatą';
  END IF;

  UPDATE public.rotation_meetings SET games = v_games, submitted_by = v_uid WHERE id = m.id;
  UPDATE public.rotation_players SET confirmed = (user_id = v_uid) WHERE meeting_id = m.id;
  IF v_control THEN
    PERFORM public.qort_rotation_complete(m.id);
    RETURN jsonb_build_object('state', 'completed');
  END IF;

  UPDATE public.rotation_meetings
  SET status = 'waiting',
      confirm_until = now() + make_interval(mins => LEAST(GREATEST(COALESCE(
        public.qort_try_int(v_stage ->> 'confirm_minutes'), 60), 5), 10080))
  WHERE id = m.id RETURNING * INTO m;
  PERFORM public.qort_rotation_close_proposal(m.id);
  PERFORM public.qort_rotation_notify(public.qort_rotation_others(m.id, v_uid), 'rotation_confirm',
    'Patvirtinkite rezultatą',
    public.qort_match_side_name(m.tournament_id, v_uid) || ' įvedė jūsų grupės rezultatus. '
      || 'Patvirtinkite arba apskųskite iki ' || public.qort_time_label(m.confirm_until)
      || '. Vėliau jie bus užskaityti ir apskųsti nebegalėsite.', m);
  RETURN jsonb_build_object('state', 'waiting');
END;
$$;

CREATE OR REPLACE FUNCTION public.rotation_confirm(p_meeting uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  m public.rotation_meetings := public.qort_rotation_mine(p_meeting);
BEGIN
  IF m.status <> 'waiting' OR m.submitted_by = auth.uid() THEN
    RAISE EXCEPTION 'Patvirtinti nereikia';
  END IF;
  UPDATE public.rotation_players SET confirmed = true WHERE meeting_id = m.id AND user_id = auth.uid();
  UPDATE public.user_notifications SET read_at = now()
  WHERE user_id = auth.uid() AND type = 'rotation_confirm' AND read_at IS NULL
    AND payload ->> 'meeting_id' = m.id::text;
  IF EXISTS (SELECT 1 FROM public.rotation_players p WHERE p.meeting_id = m.id AND NOT p.confirmed) THEN
    RETURN jsonb_build_object('state', 'waiting');
  END IF;
  PERFORM public.qort_rotation_complete(m.id);
  RETURN jsonb_build_object('state', 'completed');
END;
$$;

CREATE OR REPLACE FUNCTION public.rotation_dispute(p_meeting uuid, p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_reason text := left(btrim(COALESCE(p_reason, '')), 500);
  m public.rotation_meetings := public.qort_rotation_mine(p_meeting);
BEGIN
  IF char_length(v_reason) < 10 THEN
    RAISE EXCEPTION 'Aprašykite, kas negerai (bent 10 ženklų)';
  END IF;
  IF m.status <> 'waiting' OR now() >= m.confirm_until THEN
    RAISE EXCEPTION 'Laikas skųsti baigėsi: rezultatas užskaitytas';
  END IF;
  IF m.submitted_by = auth.uid() THEN
    RAISE EXCEPTION 'Savo įvesto rezultato skųsti negalima';
  END IF;
  UPDATE public.rotation_meetings
  SET status = 'disputed', dispute_by = auth.uid(), dispute_reason = v_reason WHERE id = m.id;
  UPDATE public.user_notifications SET read_at = now()
  WHERE type = 'rotation_confirm' AND read_at IS NULL AND payload ->> 'meeting_id' = m.id::text;
  PERFORM public.qort_rotation_notify(
    ARRAY(SELECT t.owner_id FROM public.tournaments t WHERE t.id = m.tournament_id),
    'match_dispute', 'Naujas ginčas turnyre',
    public.qort_match_side_name(m.tournament_id, auth.uid()) || ': ' || v_reason, m);
END;
$$;

-- -----------------------------------------------------------------------------
-- 5. Organizatoriaus veiksmai
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_rotation_controlled(p_meeting uuid)
RETURNS public.rotation_meetings LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  m public.rotation_meetings;
BEGIN
  SELECT * INTO m FROM public.rotation_meetings WHERE id = p_meeting FOR UPDATE;
  IF m.id IS NULL OR NOT (COALESCE(public.qort_caller_manages_tournament(m.tournament_id), false)
                          OR COALESCE(public.qort_caller_helps_tournament(m.tournament_id), false)) THEN
    RAISE EXCEPTION 'Tai gali tik organizatorius' USING ERRCODE = '42501';
  END IF;
  IF m.status <> 'open' OR public.qort_tournament_is_closed(m.tournament_id) THEN
    RAISE EXCEPTION 'Rezultatas jau įvestas';
  END IF;
  RETURN m;
END;
$$;

CREATE OR REPLACE FUNCTION public.rotation_schedule(p_meeting uuid, p_when timestamptz, p_location text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  m public.rotation_meetings := public.qort_rotation_controlled(p_meeting);
BEGIN
  IF p_when IS NULL THEN
    RAISE EXCEPTION 'Pasirinkite laiką';
  END IF;
  PERFORM public.qort_rotation_close_proposal(m.id);
  UPDATE public.rotation_meetings
  SET scheduled_time = p_when, agreed = false, location = NULLIF(left(btrim(p_location), 120), '')
  WHERE id = m.id RETURNING * INTO m;
  PERFORM public.qort_rotation_notify(public.qort_rotation_others(m.id, auth.uid()), 'rotation_answer',
    'Paskirtas laikas', 'Žaidžiate ' || public.qort_time_label(m.scheduled_time)
      || COALESCE(', ' || m.location, '') || '.', m);
END;
$$;

-- Dingusį žaidėją pakeičia kitas turnyro dalyvis, kad likę galėtų žaisti.
CREATE OR REPLACE FUNCTION public.rotation_replace(p_meeting uuid, p_old uuid, p_new uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_seat integer;
  v_old text;
  v_new text;
  m public.rotation_meetings := public.qort_rotation_controlled(p_meeting);
BEGIN
  IF p_new IS NULL OR NOT (p_new = ANY (public.qort_rotation_pool(m.tournament_id, m.stage))) THEN
    RAISE EXCEPTION 'Pakeisti gali tik šio turnyro dalyvis';
  END IF;
  IF EXISTS (SELECT 1 FROM public.rotation_players WHERE meeting_id = m.id AND user_id = p_new) THEN
    RAISE EXCEPTION 'Šis žaidėjas jau yra grupėje';
  END IF;
  DELETE FROM public.rotation_players WHERE meeting_id = m.id AND user_id = p_old RETURNING seat INTO v_seat;
  IF v_seat IS NULL THEN
    RAISE EXCEPTION 'Šio žaidėjo grupėje nebėra';
  END IF;
  INSERT INTO public.rotation_players (meeting_id, user_id, seat) VALUES (m.id, p_new, v_seat);
  UPDATE public.rotation_meetings
  SET games = replace(games::text, p_old::text, p_new::text)::jsonb WHERE id = m.id RETURNING * INTO m;
  PERFORM public.qort_rotation_close_proposal(m.id);
  v_old := public.qort_match_side_name(m.tournament_id, p_old);
  v_new := public.qort_match_side_name(m.tournament_id, p_new);
  PERFORM public.qort_rotation_notify(ARRAY[p_new], 'rotation_round', 'Pakviesti į grupę',
    'Žaidžiate vietoj ' || v_old || ' su: '
      || (SELECT string_agg(public.qort_match_side_name(m.tournament_id, x), ', ')
          FROM unnest(public.qort_rotation_others(m.id, p_new)) x)
      || COALESCE('. Laikas: ' || public.qort_time_label(m.scheduled_time)
                  || COALESCE(', ' || m.location, ''), '') || '.', m);
  PERFORM public.qort_rotation_notify(ARRAY[p_old], 'rotation_answer', 'Jus pakeitė kitas žaidėjas',
    'Šiame susitikime vietoj jūsų žaidžia ' || v_new || '.', m);
  PERFORM public.qort_rotation_notify(public.qort_rotation_others(m.id, p_new), 'rotation_answer',
    'Pasikeitė grupė', 'Vietoj ' || v_old || ' žaidžia ' || v_new || '.', m);
END;
$$;

-- -----------------------------------------------------------------------------
-- 6. Skaitymas
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_rotation_json(m public.rotation_meetings)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT to_jsonb(m) - ARRAY['dispute_by', 'dispute_reason', 'created_at'] || jsonb_build_object(
    'players', (SELECT jsonb_agg(jsonb_build_object(
        'id', p.user_id, 'name', public.qort_match_side_name(m.tournament_id, p.user_id),
        'accepts', p.accepts, 'confirmed', p.confirmed) ORDER BY p.seat)
      FROM public.rotation_players p WHERE p.meeting_id = m.id));
$$;

CREATE OR REPLACE FUNCTION public.rotation_state(p_tournament_id uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'stage', s.stage,
    'round', s.round,
    'stage_mode', public.qort_match_stage(p_tournament_id, s.stage) ->> 'scheduling_type',
    'rounds', public.qort_rotation_setting(public.qort_match_stage(p_tournament_id, s.stage), 'rounds'),
    'min_games', public.qort_rotation_setting(public.qort_match_stage(p_tournament_id, s.stage), 'min_games'),
    'meetings', (SELECT jsonb_agg(public.qort_rotation_json(m)
        || CASE WHEN m.status = 'disputed' AND c.control
             THEN jsonb_build_object('dispute_reason', m.dispute_reason) ELSE '{}'::jsonb END
        ORDER BY m.round DESC, m.num)
      FROM public.rotation_meetings m WHERE m.tournament_id = p_tournament_id AND m.stage = s.stage),
    'table', (SELECT COALESCE(jsonb_agg(to_jsonb(t) || jsonb_build_object(
        'name', public.qort_match_side_name(p_tournament_id, t.user_id)) ORDER BY t.place), '[]'::jsonb)
      FROM public.qort_rotation_table(p_tournament_id, s.stage) t)) ORDER BY s.stage), '[]'::jsonb)
  FROM (SELECT stage, max(round) AS round FROM public.rotation_meetings
        WHERE tournament_id = p_tournament_id GROUP BY stage) s
  CROSS JOIN (SELECT COALESCE(public.qort_caller_manages_tournament(p_tournament_id), false)
                  OR COALESCE(public.qort_caller_helps_tournament(p_tournament_id), false) AS control) c;
$$;

CREATE OR REPLACE FUNCTION public.my_rotation_meetings()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT COALESCE(jsonb_agg(public.qort_rotation_json(m) || jsonb_build_object(
    'tournament_name', t.name,
    'stage_mode', public.qort_match_stage(m.tournament_id, m.stage) ->> 'scheduling_type')
    ORDER BY m.scheduled_time NULLS LAST, m.deadline), '[]'::jsonb)
  FROM public.rotation_players me
  JOIN public.rotation_meetings m ON m.id = me.meeting_id
  JOIN public.tournaments t ON t.id = m.tournament_id
  WHERE me.user_id = auth.uid() AND m.status IN ('open', 'waiting', 'disputed')
    AND NOT public.qort_tournament_is_closed(m.tournament_id);
$$;

-- -----------------------------------------------------------------------------
-- 7. Automatika
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_rotation_tick()
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  r record;
BEGIN
  -- Laiku nepatvirtinti rezultatai užskaitomi.
  FOR r IN SELECT m.id FROM public.rotation_meetings m
           WHERE m.status = 'waiting' AND m.confirm_until <= now()
             AND NOT public.qort_tournament_is_closed(m.tournament_id)
           ORDER BY m.id FOR UPDATE SKIP LOCKED LOOP
    BEGIN
      PERFORM public.qort_rotation_complete(r.id);
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'rotation complete %: %', r.id, SQLERRM;
    END;
  END LOOP;

  -- Baigus ratą arba praėjus jo terminui pradedamas kitas.
  FOR r IN SELECT m.tournament_id, m.stage FROM public.rotation_meetings m
           WHERE NOT public.qort_tournament_is_closed(m.tournament_id)
           GROUP BY 1, 2 LOOP
    BEGIN
      PERFORM public.qort_rotation_advance(r.tournament_id, r.stage, false);
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'rotation advance %: %', r.tournament_id, SQLERRM;
    END;
  END LOOP;

  -- Priminimai likus 24 ir 2 valandoms.
  INSERT INTO public.user_notifications (user_id, type, title, body, payload)
  SELECT p.user_id, 'match_reminder',
         CASE h.hours WHEN 24 THEN 'Žaidžiate po paros' ELSE 'Žaidžiate po 2 valandų' END,
         'Turnyras „' || t.name || '“. ' || public.qort_time_label(m.scheduled_time)
           || COALESCE(', ' || m.location, '') || '. Su jumis: '
           || (SELECT string_agg(public.qort_match_side_name(m.tournament_id, x), ', ')
               FROM unnest(public.qort_rotation_others(m.id, p.user_id)) x) || '.'
           || CASE h.hours WHEN 24 THEN ' Jei negalite, perkelkite arba atšaukite programoje.' ELSE '' END,
         jsonb_build_object('tournament_id', m.tournament_id, 'meeting_id', m.id, 'key', k.key)
  FROM public.rotation_meetings m
  CROSS JOIN (VALUES (24), (2)) h(hours)
  JOIN public.rotation_players p ON p.meeting_id = m.id
  JOIN auth.users au ON au.id = p.user_id
  JOIN public.tournaments t ON t.id = m.tournament_id
  CROSS JOIN LATERAL (SELECT concat_ws(':', m.id, extract(epoch FROM m.scheduled_time)::bigint, h.hours) AS key) k
  WHERE m.status = 'open'
    AND m.scheduled_time > now() + make_interval(hours => h.hours - 1)
    AND m.scheduled_time <= now() + make_interval(hours => h.hours)
    AND NOT public.qort_tournament_is_closed(m.tournament_id)
    AND NOT EXISTS (SELECT 1 FROM public.user_notifications n
                    WHERE n.user_id = p.user_id AND n.type = 'match_reminder'
                      AND n.payload ->> 'key' = k.key);
END;
$$;

CREATE OR REPLACE FUNCTION public.qort_rotation_deadlines()
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$
  INSERT INTO public.user_notifications (user_id, type, title, body, payload)
  SELECT p.user_id, 'match_deadline',
         CASE d.days WHEN 1 THEN 'Rytoj paskutinė diena' ELSE 'Liko 3 dienos' END,
         'Turnyras „' || t.name || '“. Jūsų grupė dar nesužaidė. Sužaiskite iki '
           || to_char(m.deadline, 'MM-DD') || ' imtinai.',
         jsonb_build_object('tournament_id', m.tournament_id, 'meeting_id', m.id, 'key', k.key)
  FROM public.rotation_meetings m
  CROSS JOIN LATERAL (SELECT m.deadline - (now() AT TIME ZONE 'Europe/Vilnius')::date AS days) d
  CROSS JOIN LATERAL (SELECT concat_ws(':', m.id, m.deadline, d.days) AS key) k
  JOIN public.rotation_players p ON p.meeting_id = m.id
  JOIN auth.users au ON au.id = p.user_id
  JOIN public.tournaments t ON t.id = m.tournament_id
  WHERE m.status = 'open' AND d.days IN (1, 3)
    AND (m.scheduled_time IS NULL OR m.scheduled_time < now())
    AND COALESCE(public.qort_match_stage(m.tournament_id, m.stage) ->> 'scheduling_type', '')
        NOT LIKE 'Organizatorius%'
    AND NOT public.qort_tournament_is_closed(m.tournament_id)
    AND NOT EXISTS (SELECT 1 FROM public.user_notifications n
                    WHERE n.user_id = p.user_id AND n.type = 'match_deadline'
                      AND n.payload ->> 'key' = k.key);
$$;

SELECT cron.schedule('qort_rotation_tick', '*/5 * * * *', 'SELECT public.qort_rotation_tick();');
SELECT cron.schedule('qort_rotation_deadlines', '0 8 * * *', 'SELECT public.qort_rotation_deadlines();');

-- Baigus ar atšaukus turnyrą, nesužaisti susitikimai uždaromi.
CREATE OR REPLACE FUNCTION public.qort_rotation_tournament_closed()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  UPDATE public.rotation_meetings SET status = 'cancelled'
  WHERE tournament_id = NEW.id AND status <> 'completed';
  RETURN NULL;
END;
$$;
DROP TRIGGER IF EXISTS qort_rotation_tournament_closed ON public.tournaments;
CREATE TRIGGER qort_rotation_tournament_closed
  AFTER UPDATE ON public.tournaments
  FOR EACH ROW
  WHEN ((NEW.finished_at IS NOT NULL AND OLD.finished_at IS NULL)
        OR (NEW.status = 'cancelled' AND OLD.status IS DISTINCT FROM 'cancelled'))
  EXECUTE FUNCTION public.qort_rotation_tournament_closed();

-- -----------------------------------------------------------------------------
-- 8. Esamos funkcijos: ta pati logika, papildyta besikeičiančiomis poromis
-- -----------------------------------------------------------------------------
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
  v_t record;
  v_custom_pool integer := 0;
  v_row record;
  v_awarded integer := 0;
  v_pool integer := 0;
  v_count integer;
  v_unplayed integer;
  v_rotating uuid[];
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_t FROM public.tournaments WHERE id = p_tournament_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_found');
  END IF;
  IF NOT public.qort_caller_manages_tournament(p_tournament_id) THEN
    RAISE EXCEPTION 'only tournament managers can finalize' USING ERRCODE = '42501';
  END IF;
  IF v_t.finished_at IS NOT NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'already_finished');
  END IF;
  IF v_t.status = 'cancelled' THEN
    RETURN jsonb_build_object('success', false, 'error', 'cancelled');
  END IF;
  IF jsonb_typeof(p_results) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'p_results must be a JSON array';
  END IF;

  SELECT COUNT(*)::int INTO v_count
  FROM public.tournament_participants WHERE tournament_id = p_tournament_id;
  IF v_count = 0 THEN
    RETURN jsonb_build_object('success', false, 'error', 'no_participants');
  END IF;

  -- Individualus RP fondas — tik patvirtintam renginiui arba admino turnyrui.
  IF COALESCE(v_t.rp_value, 0) > 0 AND (
      EXISTS (SELECT 1 FROM public.events e
              WHERE e.id = v_t.event_id AND e.approval_status = 'approved')
      OR EXISTS (SELECT 1 FROM public.profiles p
                 WHERE p.id = v_t.owner_id
                   AND (p.is_super_admin = true OR p.is_admin = true
                        OR lower(coalesce(p.role, '')) IN ('admin', 'superadmin')))
  ) THEN
    v_custom_pool := v_t.rp_value;
  END IF;

  -- Besikeičiančių porų rezultatas priklauso ir nuo porininko, todėl RP už jį
  -- neskiriami.
  SELECT COALESCE(array_agg(DISTINCT u.id::uuid), '{}') INTO v_rotating
  FROM public.rotation_meetings r
  CROSS JOIN LATERAL jsonb_array_elements(r.games) g
  CROSS JOIN LATERAL jsonb_array_elements_text((g -> 'a') || (g -> 'b')) u(id)
  WHERE r.tournament_id = p_tournament_id AND r.status = 'completed'
    AND jsonb_typeof(g -> 's') = 'array';

  FOR v_row IN
    WITH played AS (
      -- Žaidė = dalyvavo įvykusiame mače. BYE ir neatvykusiojo techninis
      -- pralaimėjimas (walkover) žaidimu nelaikomi.
      SELECT DISTINCT u.uid
      FROM public.matches m
      CROSS JOIN LATERAL (VALUES (m.player1_id), (m.player2_id)) u(uid)
      WHERE m.tournament_id = p_tournament_id
        AND m.status = 'completed'
        AND m.player1_id IS NOT NULL AND m.player2_id IS NOT NULL
        AND COALESCE(m.match_details->>'score_str', '') <> 'BYE'
        AND NOT (COALESCE(m.match_details->>'walkover', '') = 'true'
                 AND u.uid IS DISTINCT FROM m.winner_id)
      UNION
      SELECT unnest(v_rotating)
    ),
    input AS (
      SELECT DISTINCT ON (r->>'participant_id')
             r->>'participant_id' AS pid,
             (r->>'final_place')::int AS place,
             COALESCE(r->>'group', '') AS grp,
             LEAST(GREATEST(COALESCE((r->>'earned_xp')::int, 0), 0), 10000) AS xp
      FROM jsonb_array_elements(p_results) r
      ORDER BY r->>'participant_id'
    ),
    ranked AS (
      SELECT tp.id, tp.user_id, COALESCE(i.xp, 0) AS xp,
             COALESCE(i.grp, '') AS grp,
             rank() OVER g AS place,
             COUNT(*) OVER (PARTITION BY COALESCE(i.grp, ''),
                            COALESCE(i.place, 1000000)) AS tied,
             COUNT(*) OVER (PARTITION BY COALESCE(i.grp, '')) AS grp_size,
             COUNT(*) OVER () AS total
      FROM public.tournament_participants tp
      JOIN played p ON p.uid = tp.user_id
      LEFT JOIN input i ON i.pid = tp.id::text
      WHERE tp.tournament_id = p_tournament_id
      WINDOW g AS (PARTITION BY COALESCE(i.grp, '')
                   ORDER BY COALESCE(i.place, 1000000))
    ),
    pooled AS (
      SELECT r.*,
             CASE WHEN v_custom_pool > 0
                  THEN ROUND(v_custom_pool * r.grp_size::numeric / r.total)::int
                  ELSE GREATEST(r.grp_size, 2)::int * 10 END AS pool
      FROM ranked r
    )
    SELECT p.*,
           (SELECT ROUND(AVG(public.qort_rp_for_place(s::int, p.pool)))::int
            FROM generate_series(p.place, p.place + p.tied - 1) s) AS rp
    FROM pooled p
  LOOP
    IF v_row.user_id = ANY (v_rotating) THEN
      v_row.rp := 0;
    END IF;
    UPDATE public.tournament_participants
    SET final_place = v_row.place, earned_rp = v_row.rp, earned_xp = v_row.xp
    WHERE id = v_row.id;

    IF NOT v_row.user_id = ANY (v_rotating) THEN
      PERFORM public.award_user_sport_rp(
        v_row.user_id, COALESCE(v_t.sport, 'Tenisas'), v_row.rp,
        COALESCE(v_t.name, 'Turnyras'));
    END IF;
    v_awarded := v_awarded + 1;
  END LOOP;

  IF v_awarded = 0 THEN
    RETURN jsonb_build_object('success', false, 'error', 'nothing_played');
  END IF;

  UPDATE public.tournament_participants tp
  SET final_place = NULL, earned_rp = 0, earned_xp = 0
  WHERE tp.tournament_id = p_tournament_id
    AND NOT tp.user_id = ANY (v_rotating)
    AND NOT EXISTS (
      SELECT 1 FROM public.matches m
      WHERE m.tournament_id = p_tournament_id AND m.status = 'completed'
        AND m.player1_id IS NOT NULL AND m.player2_id IS NOT NULL
        AND COALESCE(m.match_details->>'score_str', '') <> 'BYE'
        AND (m.winner_id = tp.user_id
             OR (tp.user_id IN (m.player1_id, m.player2_id)
                 AND COALESCE(m.match_details->>'walkover', '') <> 'true')));

  UPDATE public.matches
  SET status = 'cancelled',
      match_details = COALESCE(match_details, '{}'::jsonb)
                      || jsonb_build_object('outcome', 'not_played')
  WHERE tournament_id = p_tournament_id
    AND status IS DISTINCT FROM 'completed'
    AND status IS DISTINCT FROM 'cancelled';
  GET DIAGNOSTICS v_unplayed = ROW_COUNT;

  UPDATE public.tournaments
  SET status = 'finished', finished_at = NOW()
  WHERE id = p_tournament_id;

  SELECT COALESCE(SUM(earned_rp), 0)::int INTO v_pool
  FROM public.tournament_participants WHERE tournament_id = p_tournament_id;

  RETURN jsonb_build_object(
    'success', true,
    'rp_total', v_pool,
    'awarded', v_awarded,
    'participant_count', v_count,
    'unplayed_matches', v_unplayed
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.qort_plays_rotation(p_tournament_id uuid, p_user_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (SELECT 1 FROM public.rotation_players p
                 JOIN public.rotation_meetings m ON m.id = p.meeting_id
                 WHERE m.tournament_id = p_tournament_id AND p.user_id = p_user_id);
$$;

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
               AND OLD.user_id IN (m.player1_id, m.player2_id))
     OR public.qort_plays_rotation(OLD.tournament_id, OLD.user_id) THEN
    RAISE EXCEPTION 'Turnyras jau prasidėjo — dalyvio pašalinti nebegalima'
      USING ERRCODE = '42501';
  END IF;
  RETURN OLD;
END;
$$;

-- -----------------------------------------------------------------------------
-- 9. Teisės
-- -----------------------------------------------------------------------------
REVOKE EXECUTE ON FUNCTION
  public.qort_is_rotation_stage(jsonb),
  public.qort_rotation_setting(jsonb, text),
  public.qort_rotation_games(uuid[]),
  public.qort_rotation_pool(uuid, text),
  public.qort_rotation_table(uuid, text),
  public.qort_rotation_notify(uuid[], text, text, text, public.rotation_meetings),
  public.qort_rotation_others(uuid, uuid),
  public.qort_rotation_draw(uuid, text, integer),
  public.qort_rotation_advance(uuid, text, boolean),
  public.qort_player_busy(uuid, timestamptz, uuid),
  public.qort_rotation_mine(uuid),
  public.qort_rotation_close_proposal(uuid),
  public.qort_rotation_xp(uuid, text, public.rotation_meetings),
  public.qort_rotation_complete(uuid),
  public.qort_rotation_controlled(uuid),
  public.qort_rotation_json(public.rotation_meetings),
  public.qort_rotation_tick(),
  public.qort_rotation_deadlines(),
  public.qort_rotation_tournament_closed()
FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION
  public.rotation_start(uuid, text, boolean),
  public.rotation_reset(uuid),
  public.rotation_next_round(uuid, text),
  public.rotation_propose(uuid, timestamptz, text),
  public.rotation_answer(uuid, boolean, timestamptz),
  public.rotation_cancel(uuid, text, timestamptz),
  public.rotation_submit(uuid, jsonb),
  public.rotation_confirm(uuid),
  public.rotation_dispute(uuid, text),
  public.rotation_schedule(uuid, timestamptz, text),
  public.rotation_replace(uuid, uuid, uuid),
  public.rotation_state(uuid),
  public.my_rotation_meetings()
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.rotation_start(uuid, text, boolean),
  public.rotation_reset(uuid),
  public.rotation_next_round(uuid, text),
  public.rotation_propose(uuid, timestamptz, text),
  public.rotation_answer(uuid, boolean, timestamptz),
  public.rotation_cancel(uuid, text, timestamptz),
  public.rotation_submit(uuid, jsonb),
  public.rotation_confirm(uuid),
  public.rotation_dispute(uuid, text),
  public.rotation_schedule(uuid, timestamptz, text),
  public.rotation_replace(uuid, uuid, uuid),
  public.rotation_state(uuid),
  public.my_rotation_meetings()
TO authenticated;
REVOKE EXECUTE ON FUNCTION public.qort_plays_rotation(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.qort_plays_rotation(uuid, uuid) TO authenticated;

COMMIT;
