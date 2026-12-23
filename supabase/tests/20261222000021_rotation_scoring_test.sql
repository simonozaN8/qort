-- Besikeičiančios poros: taškais arba setais. Leidžiama vienoje transakcijoje po migracijos turinio
-- (be jos BEGIN/COMMIT); pabaigoje viskas atšaukiama.
CREATE TEMP TABLE t_ids (k text PRIMARY KEY, id uuid) ON COMMIT DROP;
GRANT SELECT, INSERT ON t_ids TO authenticated;
CREATE FUNCTION pg_temp.i(p text) RETURNS uuid LANGUAGE sql AS 'SELECT id FROM t_ids WHERE k = p';
CREATE FUNCTION pg_temp.login(p uuid) RETURNS void LANGUAGE sql AS
  $$SELECT set_config('request.jwt.claims', json_build_object('sub', p, 'role', 'authenticated')::text, true)$$;
CREATE FUNCTION pg_temp.ok(p boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS
  $$BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FAIL: %', p_msg; END IF; END$$;
CREATE FUNCTION pg_temp.fails(p_sql text, p_like text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN EXECUTE p_sql; EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE '%' || p_like || '%' THEN RETURN; END IF;
    RAISE EXCEPTION 'FAIL: laukta „%“, gauta „%“', p_like, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL: klaidos nebuvo: %', p_sql;
END$$;
CREATE FUNCTION pg_temp.m(p uuid) RETURNS public.rotation_meetings LANGUAGE sql SECURITY DEFINER AS
  $$SELECT * FROM public.rotation_meetings WHERE id = p$$;
CREATE FUNCTION pg_temp.seat(p uuid, n integer) RETURNS uuid LANGUAGE sql SECURITY DEFINER AS
  $$SELECT user_id FROM public.rotation_players WHERE meeting_id = p AND seat = n$$;
CREATE FUNCTION pg_temp.notes(p_user uuid, p_type text) RETURNS bigint LANGUAGE sql SECURITY DEFINER AS
  $$SELECT count(*) FROM public.user_notifications WHERE user_id = p_user AND type = p_type
      AND payload ->> 'tournament_id' = pg_temp.i('t')::text$$;
CREATE FUNCTION pg_temp.w(p_hours numeric) RETURNS timestamptz LANGUAGE sql STABLE AS
  $$SELECT date_trunc('minute', now()) + p_hours * interval '1 hour'$$;
CREATE FUNCTION pg_temp.meeting(p_round integer, p_num integer) RETURNS uuid LANGUAGE sql SECURITY DEFINER AS
  $$SELECT id FROM public.rotation_meetings WHERE tournament_id = pg_temp.i('t') AND round = p_round AND num = p_num$$;

CREATE FUNCTION pg_temp.row_(p uuid) RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS
  $$SELECT to_jsonb(t) FROM public.qort_rotation_table(pg_temp.i('t'), 'r') t WHERE t.user_id = p$$;
CREATE FUNCTION pg_temp.stage(p jsonb) RETURNS void LANGUAGE sql SECURITY DEFINER AS
  $$UPDATE public.tournaments SET stages_config = jsonb_build_array((stages_config -> 0) || p) WHERE id = pg_temp.i('t')$$;

-- 1. Numatytos reikšmės ir ribos.
SELECT pg_temp.ok(public.qort_rotation_scoring('{}') ->> 'scoring' = 'points', 'numatyta taškais');
SELECT pg_temp.ok(public.qort_rotation_scoring('{"scoring":"sets","sets_to_win":9,"set_to":"x"}')
  = '{"scoring":"sets","sets_to_win":3,"set_to":6,"last_set_to":0,"set_unit":"games"}', 'setų ribos');

DO $$
DECLARE u uuid[]; t uuid := gen_random_uuid();
BEGIN
  SELECT array_agg(id) INTO u FROM (
    SELECT p.id FROM public.profiles p JOIN auth.users a ON a.id = p.id
    WHERE NOT COALESCE(p.is_super_admin, false) AND NOT COALESCE(p.is_admin, false)
      AND NOT EXISTS (SELECT 1 FROM public.push_subscriptions s WHERE s.user_id = p.id)
    ORDER BY p.id LIMIT 5) x;
  INSERT INTO t_ids VALUES ('t', t), ('owner', u[5]);
  INSERT INTO public.tournaments (id, name, sport, status, owner_id, format_code, max_participants, stages_config)
  VALUES (t, 'Setai', 'Tenisas', 'open', u[5], '2v2', 300, jsonb_build_array(jsonb_build_object(
    'id','r','name','Setai','format','Rotating Partners (Besikeičiančios poros)','division','Visi','rotation_final',false,
    'rotation_rounds',2,'rotation_min_games',3,'scheduling_type','Tik Žaidėjai (Patys tariasi)',
    'scoring','sets','sets_to_win',2,'set_to',6,'last_set_to',10,'set_unit','games')));
  INSERT INTO public.tournament_participants (tournament_id, user_id, team_name)
  SELECT t, u[x], 'Ž' || x FROM generate_series(1, 4) x;
END$$;
SET LOCAL ROLE authenticated;
SELECT pg_temp.login(pg_temp.i('owner'));
SELECT public.rotation_start(pg_temp.i('t'), 'r', false);
RESET ROLE;
INSERT INTO t_ids SELECT 'm', pg_temp.meeting(1, 1);
INSERT INTO t_ids SELECT 's' || seat, user_id FROM public.rotation_players WHERE meeting_id = pg_temp.i('m');
SET LOCAL ROLE authenticated;

-- 2. Taisyklės pasiekia programėlę.
SELECT pg_temp.ok(public.rotation_state(pg_temp.i('t')) -> 0 -> 'scoring' ->> 'sets_to_win' = '2', 'taisyklės etape');
SELECT pg_temp.login(pg_temp.i('s1'));
SELECT pg_temp.ok((SELECT x -> 'scoring' ->> 'scoring' FROM jsonb_array_elements(public.my_rotation_meetings()) x
  WHERE x ->> 'id' = pg_temp.i('m')::text) = 'sets', 'taisyklės mano grupėje');

-- 3. Kas netinka.
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m'), '[[6,4],null,null]'), 'vedami setai');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m'), '[[],null,null]'), 'vedami setai');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m'), '[[[6,4],[1,6],[6,1],[6,0]],null,null]'), 'Per daug');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m'), '[[[6,4],[6]],null,null]'), 'nuo 0 iki 99');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m'), '[[[6,4],[6,null]],null,null]'), 'nuo 0 iki 99');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m'), '[[[6,4],[0,0]],null,null]'), 'tuščią');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m'), '[null,null,null]'), 'bent vieno');

-- 4. Trys mačai: 2:1 su trumpu lemiamu setu, 2:0, nebaigtas 1:1.
SELECT public.rotation_submit(pg_temp.i('m'), '[[[7,6],[0,6],[10,8]],[[6,0],[6,0]],[[6,4],[4,6]]]');
SELECT pg_temp.ok((pg_temp.m(pg_temp.i('m'))).games -> 0 -> 's' = '[2, 1]', 'setai suskaičiuoti');
SELECT pg_temp.ok((pg_temp.m(pg_temp.i('m'))).games -> 0 -> 'sets' = '[[7,6],[0,6],[10,8]]', 'setai išsaugoti');
RESET ROLE;
UPDATE public.rotation_meetings SET confirm_until = now() - interval '1 minute' WHERE id = pg_temp.i('m');
SELECT public.qort_rotation_tick();
SELECT pg_temp.ok((SELECT sum((pg_temp.row_(pg_temp.i('s' || n)) ->> 'wins')::int) FROM generate_series(1, 4) n) = 4, 'keturios pergalės');
DO $$
DECLARE g jsonb := (pg_temp.m(pg_temp.i('m'))).games; w text; l text; r jsonb;
BEGIN
  -- Laimėjęs abu baigtus mačus ir abu pralaimėjęs.
  SELECT p INTO w FROM jsonb_array_elements_text(g -> 0 -> 'a') p WHERE (g -> 1 -> 'a') ? p;
  SELECT p INTO l FROM jsonb_array_elements_text(g -> 0 -> 'b') p WHERE (g -> 1 -> 'b') ? p;
  r := pg_temp.row_(w::uuid);
  PERFORM pg_temp.ok((r ->> 'place')::int = 1 AND (r ->> 'wins')::int = 2 AND (r ->> 'games')::int = 3, 'pirmas ' || r::text);
  -- 7+0+1 ir 12, lygiame mače po 10.
  PERFORM pg_temp.ok((r ->> 'points')::int = 30 AND (r ->> 'against')::int = 22, 'geimai ' || r::text);
  PERFORM pg_temp.ok((r ->> 'average')::numeric = 0.83, 'dalis ' || r::text);
  r := pg_temp.row_(l::uuid);
  PERFORM pg_temp.ok((r ->> 'place')::int = 4 AND (r ->> 'points')::int = 22, 'paskutinis ' || r::text);
END$$;

-- 5. Daugiau geimų surinkęs pralaimėtojas nelenkia laimėtojo; tinklinio trumpas setas skaičiuojamas taškais.
UPDATE public.rotation_meetings SET games = jsonb_set(jsonb_set(jsonb_set(games, '{0}', (games -> 0) || '{"s":[2,1],"sets":[[7,6],[0,6],[7,6]]}'),
  '{1}', (games -> 1) || '{"s":null}'), '{2}', (games -> 2) || '{"s":null}') WHERE id = pg_temp.i('m');
SELECT pg_temp.stage('{"rotation_min_games":1,"last_set_to":0}');
SELECT pg_temp.ok((pg_temp.row_(((pg_temp.m(pg_temp.i('m'))).games #>> '{0,a,0}')::uuid) - 'user_id')
  = '{"wins":1,"games":1,"place":1,"enough":true,"points":14,"against":18,"average":1.00}', 'laimėtojas pirmas');
SELECT pg_temp.stage('{"set_to":25,"last_set_to":15,"set_unit":"points"}');
SELECT pg_temp.ok(pg_temp.row_(((pg_temp.m(pg_temp.i('m'))).games #>> '{0,a,0}')::uuid) ->> 'points' = '14', 'tinklinis taškais');

SET LOCAL ROLE authenticated;
SELECT pg_temp.fails('SELECT public.qort_rotation_score(''[1,2]'')', 'permission denied');
RESET ROLE;
DO $$ BEGIN RAISE EXCEPTION 'ALL_TESTS_PASSED'; END $$;
