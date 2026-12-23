-- Besikeičiančios poros: žaidžiantis organizatorius. Leidžiama vienoje transakcijoje po migracijos turinio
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

DO $$
DECLARE u uuid[]; t uuid := gen_random_uuid(); i integer;
BEGIN
  SELECT array_agg(id) INTO u FROM (
    SELECT p.id FROM public.profiles p JOIN auth.users a ON a.id = p.id
    WHERE NOT COALESCE(p.is_super_admin, false) AND NOT COALESCE(p.is_admin, false)
      AND NOT EXISTS (SELECT 1 FROM public.push_subscriptions s WHERE s.user_id = p.id)
      AND NOT EXISTS (SELECT 1 FROM public.matches q WHERE p.id IN (q.player1_id, q.player2_id)
                      AND q.status IN ('pending','scheduled','active') AND COALESCE(q.scheduled_time, q.match_date) IS NOT NULL)
    ORDER BY p.id LIMIT 14) x;
  PERFORM pg_temp.ok(cardinality(u) = 14, 'reikia 14 vartotojų, yra ' || COALESCE(cardinality(u), 0));
  INSERT INTO t_ids VALUES ('t', t), ('owner', u[14]), ('late', u[13]);
  INSERT INTO t_ids SELECT 'p' || x, u[x] FROM generate_series(1, 12) x;
  INSERT INTO public.tournaments (id, name, sport, status, owner_id, format_code, max_participants, stages_config)
  VALUES (t, 'Poros', 'Tenisas', 'open', u[14], '2v2', 300, jsonb_build_array(jsonb_build_object(
    'id','r','name','Poros','format','Rotating Partners (Besikeičiančios poros)','division','Visi',
    'rotation_rounds',2,'rotation_days',7,'rotation_min_games',3,'scheduling_type','Tik Žaidėjai (Patys tariasi)')));
  INSERT INTO public.tournament_participants (tournament_id, user_id, team_name)
  SELECT t, u[x], 'Ž' || x FROM generate_series(1, 7) x
  UNION ALL SELECT t, u[14], 'Org';
  INSERT INTO public.tournament_helpers (tournament_id, user_id) VALUES (t, u[12]);
END$$;

SET LOCAL ROLE authenticated;

-- 1. Eiga prieš sudarant ir pirmame rate.
SELECT pg_temp.login(pg_temp.i('owner'));
SELECT pg_temp.ok(NOT public.my_rotation_progress() ? pg_temp.i('t')::text, 'dar nesudaryta');
SELECT public.rotation_start(pg_temp.i('t'), 'r', false);
SELECT pg_temp.ok(public.my_rotation_progress() -> pg_temp.i('t')::text = '{"done": 0, "rounds": 2}', 'pradžia 0 iš 2');

RESET ROLE;
INSERT INTO t_ids SELECT 'own', p.meeting_id FROM public.rotation_players p
  JOIN public.rotation_meetings m ON m.id = p.meeting_id
  WHERE m.tournament_id = pg_temp.i('t') AND p.user_id = pg_temp.i('owner');
INSERT INTO t_ids SELECT 'other', id FROM public.rotation_meetings
  WHERE tournament_id = pg_temp.i('t') AND id <> pg_temp.i('own');
INSERT INTO t_ids SELECT 'mate' || row_number() OVER (ORDER BY seat), user_id FROM public.rotation_players
  WHERE meeting_id = pg_temp.i('own') AND user_id <> pg_temp.i('owner');
SET LOCAL ROLE authenticated;

-- 2. Savo grupė: laukia kitų, pats pakeisti nebegali.
SELECT pg_temp.ok(public.rotation_submit(pg_temp.i('own'), '[[16,8],[20,4],null]') ->> 'state' = 'waiting', 'organizatorius laukia kitų');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('own'), '[[24,0],[20,4],null]'), 'jau įvestas');
SELECT pg_temp.fails(format('SELECT public.rotation_confirm(%L)', pg_temp.i('own')), 'nereikia');
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('mate1'), 'rotation_confirm') = 1, 'kitiems pranešta');

-- 3. Ginčas: sužino organizatorius ir nežaidžiantis padėjėjas.
SELECT pg_temp.login(pg_temp.i('mate1'));
SELECT public.rotation_dispute(pg_temp.i('own'), 'Antras mačas buvo 18:6');
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('owner'), 'match_dispute') = 1, 'ginčas organizatoriui');
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('p12'), 'match_dispute') = 1, 'ginčas padėjėjui');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('own'), '[[1,0],[1,0],null]'), 'jau įvestas');
SELECT pg_temp.login(pg_temp.i('owner'));
SELECT pg_temp.ok(public.rotation_submit(pg_temp.i('own'), '[[16,8],[18,6],null]') ->> 'state' = 'waiting', 'pataisyta vėl tvirtinama');
SELECT pg_temp.ok((pg_temp.m(pg_temp.i('own'))).dispute_by IS NULL, 'ginčas uždarytas');
SELECT pg_temp.login(pg_temp.i('mate1')); SELECT public.rotation_confirm(pg_temp.i('own'));
SELECT pg_temp.login(pg_temp.i('mate2')); SELECT public.rotation_confirm(pg_temp.i('own'));
SELECT pg_temp.login(pg_temp.i('mate3'));
SELECT pg_temp.ok(public.rotation_confirm(pg_temp.i('own')) ->> 'state' = 'completed', 'visi patvirtino');

-- 4. Užskaityto savo rezultato nekeičia, padėjėjas gali.
SELECT pg_temp.login(pg_temp.i('owner'));
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('own'), '[[24,0],[24,0],null]'), 'keisti negalite');
SELECT pg_temp.login(pg_temp.i('p12'));
SELECT pg_temp.ok(public.rotation_submit(pg_temp.i('own'), '[[16,8],[17,7],null]') ->> 'state' = 'completed', 'padėjėjas pataiso');

-- 5. Kita grupė: organizatorius nusprendžia iškart, prasideda antras ratas.
SELECT pg_temp.login(pg_temp.i('owner'));
SELECT pg_temp.ok(public.my_rotation_progress() -> pg_temp.i('t')::text ->> 'done' = '0', 'ratas dar nebaigtas');
SELECT pg_temp.ok(public.rotation_submit(pg_temp.i('other'), '[[10,9],[8,9],[7,7]]') ->> 'state' = 'completed', 'svetima iškart');
SELECT pg_temp.ok(public.my_rotation_progress() -> pg_temp.i('t')::text = '{"done": 1, "rounds": 2}', 'pusė');
SELECT pg_temp.ok(public.rotation_submit(pg_temp.i('other'), '[[10,8],[8,9],[7,7]]') ->> 'state' = 'completed', 'svetimą gali taisyti');

-- 6. Etape, kur rezultatus veda organizatorius, savo grupę jis irgi įveda tvirtinti.
RESET ROLE;
UPDATE public.tournaments SET stages_config = jsonb_set(stages_config, '{0,scheduling_type}', '"Organizatorius (Griežtas laikas)"')
WHERE id = pg_temp.i('t');
INSERT INTO t_ids SELECT 'own2', p.meeting_id FROM public.rotation_players p
  JOIN public.rotation_meetings m ON m.id = p.meeting_id
  WHERE m.tournament_id = pg_temp.i('t') AND m.round = 2 AND p.user_id = pg_temp.i('owner');
INSERT INTO t_ids SELECT 'mateB', user_id FROM public.rotation_players
  WHERE meeting_id = pg_temp.i('own2') AND user_id <> pg_temp.i('owner') LIMIT 1;
SET LOCAL ROLE authenticated;
SELECT pg_temp.login(pg_temp.i('mateB'));
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('own2'), '[[1,0],[1,0],[1,0]]'), 'įveda organizatorius');
SELECT pg_temp.login(pg_temp.i('owner'));
SELECT pg_temp.ok(public.rotation_submit(pg_temp.i('own2'), '[[1,0],[1,0],[1,0]]') ->> 'state' = 'waiting', 'organizatoriaus etape irgi laukia');

-- 7. Laikui suėjus užskaitoma; baigus viską — 2 iš 2.
SELECT public.rotation_submit(id, '[[1,0],[1,0],[1,0]]') FROM (
  SELECT (x ->> 'id')::uuid AS id FROM jsonb_array_elements(public.rotation_state(pg_temp.i('t'))) s,
    jsonb_array_elements(s -> 'meetings') x WHERE (x ->> 'round')::int = 2 AND x ->> 'status' = 'open') q;
RESET ROLE;
UPDATE public.rotation_meetings SET confirm_until = now() - interval '1 minute' WHERE id = pg_temp.i('own2');
SELECT public.qort_rotation_tick();
SET LOCAL ROLE authenticated;
SELECT pg_temp.ok((pg_temp.m(pg_temp.i('own2'))).status = 'completed', 'užskaityta laikui suėjus');
SELECT pg_temp.ok(public.my_rotation_progress() -> pg_temp.i('t')::text = '{"done": 2, "rounds": 2}', 'viskas');

-- 8. Kito vartotojo turnyrai nerodomi, neprisijungusiam neprieinama.
SELECT pg_temp.login(pg_temp.i('late'));
SELECT pg_temp.ok(NOT public.my_rotation_progress() ? pg_temp.i('t')::text, 'svetimas turnyras');
SET LOCAL ROLE anon;
SELECT pg_temp.fails('SELECT public.my_rotation_progress()', 'permission denied');
RESET ROLE;

DO $$ BEGIN RAISE EXCEPTION 'ALL_TESTS_PASSED'; END $$;
