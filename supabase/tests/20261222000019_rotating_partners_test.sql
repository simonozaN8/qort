-- Besikeičiančios poros. Leidžiama vienoje transakcijoje po migracijos turinio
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

-- 1. Mačų schemos: poros nesikartoja, visi žaidžia vienodai.
DO $$
DECLARE n integer; ids uuid[]; g jsonb; v integer; w integer; d integer;
BEGIN
  FOR n IN 4..7 LOOP
    SELECT array_agg(gen_random_uuid()) INTO ids FROM generate_series(1, n);
    g := public.qort_rotation_games(ids);
    SELECT count(*), count(DISTINCT LEAST(x->>0, x->>1) || GREATEST(x->>0, x->>1)) INTO v, d
    FROM jsonb_array_elements(g) e, LATERAL (VALUES (e->'a'), (e->'b')) s(x);
    PERFORM pg_temp.ok(v = d, n || ': porininkai kartojasi');
    SELECT min(c), max(c) INTO v, w FROM (
      SELECT count(*) c FROM jsonb_array_elements(g) e, jsonb_array_elements_text((e->'a') || (e->'b')) p GROUP BY p) q;
    PERFORM pg_temp.ok(v = w AND v = CASE n WHEN 4 THEN 3 ELSE 4 END, n || ': nevienodai mačų');
    PERFORM pg_temp.ok((SELECT bool_and((SELECT count(DISTINCT p) FROM jsonb_array_elements_text((e->'a') || (e->'b')) p) = 4)
      FROM jsonb_array_elements(g) e), n || ': žaidėjas prieš save');
  END LOOP;
END$$;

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
    'rotation_rounds',3,'rotation_days',7,'rotation_min_games',3,'scheduling_type','Tik Žaidėjai (Patys tariasi)')));
  INSERT INTO public.tournament_participants (tournament_id, user_id, team_name)
  SELECT t, u[x], 'Ž' || x FROM generate_series(1, 12) x;
END$$;

SET LOCAL ROLE authenticated;

-- 2. Sudaro tik organizatorius.
SELECT pg_temp.login(pg_temp.i('p1'));
SELECT pg_temp.fails(format('SELECT public.rotation_start(%L, %L, false)', pg_temp.i('t'), 'r'), 'tik organizatorius');
SELECT pg_temp.fails('SELECT * FROM public.rotation_meetings', 'permission denied');
SELECT pg_temp.fails(format('SELECT public.qort_rotation_draw(%L, %L, 1)', pg_temp.i('t'), 'r'), 'permission denied');
SELECT pg_temp.login(pg_temp.i('owner'));
SELECT pg_temp.ok(public.rotation_start(pg_temp.i('t'), 'r', false) = 3, '12 žaidėjų – 3 ketvertai');
SELECT pg_temp.ok(jsonb_array_length(public.rotation_state(pg_temp.i('t')) -> 0 -> 'meetings') = 3, 'būsena');
INSERT INTO t_ids VALUES ('m1', pg_temp.meeting(1, 1)), ('m2', pg_temp.meeting(1, 2)), ('m3', pg_temp.meeting(1, 3));
INSERT INTO t_ids SELECT 'a' || x, pg_temp.seat(pg_temp.i('m1'), x) FROM generate_series(1, 4) x;
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('a1'), 'rotation_round') = 1, 'pranešta apie grupę');
SELECT pg_temp.ok((pg_temp.m(pg_temp.i('m1'))).deadline = (now() AT TIME ZONE 'Europe/Vilnius')::date + 7, 'terminas');

-- 3. Laikas galioja tik tikus visiems.
SELECT pg_temp.login(pg_temp.i('a1'));
SELECT pg_temp.fails(format('SELECT public.rotation_propose(%L, %L, %L)', pg_temp.i('m2'), pg_temp.w(48), 'SEB'), 'nežaidžiate');
SELECT pg_temp.fails(format('SELECT public.rotation_propose(%L, %L, %L)', pg_temp.i('m1'), pg_temp.w(24 * 9), 'SEB'), 'Sužaisti reikia iki');
SELECT pg_temp.ok((public.rotation_propose(pg_temp.i('m1'), pg_temp.w(48), 'SEB 1') ->> 'xp')::int = 10, 'XP už siūlymą');
SELECT pg_temp.ok((public.rotation_propose(pg_temp.i('m1'), pg_temp.w(48), 'SEB 1') ->> 'xp')::int = 0, 'XP tik kartą');
SELECT pg_temp.fails(format('SELECT public.rotation_answer(%L, true, %L)', pg_temp.i('m1'), pg_temp.w(48)), 'jūsų pačių');
SELECT pg_temp.login(pg_temp.i('a2'));
SELECT pg_temp.fails(format('SELECT public.rotation_answer(%L, true, %L)', pg_temp.i('m1'), pg_temp.w(50)), 'nebegalioja');
SELECT pg_temp.ok(public.rotation_answer(pg_temp.i('m1'), true, pg_temp.w(48)) ->> 'state' = 'waiting', 'laukiama kitų');
SELECT pg_temp.login(pg_temp.i('a3'));
SELECT pg_temp.ok(public.rotation_answer(pg_temp.i('m1'), false, pg_temp.w(48)) ->> 'state' = 'rejected', 'netinka');
SELECT pg_temp.ok((pg_temp.m(pg_temp.i('m1'))).proposed_time IS NULL, 'siūlymas uždarytas');
SELECT public.rotation_propose(pg_temp.i('m1'), pg_temp.w(50), 'SEB 2');
SELECT pg_temp.login(pg_temp.i('a1')); SELECT public.rotation_answer(pg_temp.i('m1'), true, pg_temp.w(50));
SELECT pg_temp.login(pg_temp.i('a2')); SELECT public.rotation_answer(pg_temp.i('m1'), true, pg_temp.w(50));
SELECT pg_temp.ok((pg_temp.m(pg_temp.i('m1'))).scheduled_time IS NULL, 'trijų neužtenka');
SELECT pg_temp.login(pg_temp.i('a4'));
SELECT pg_temp.ok(public.rotation_answer(pg_temp.i('m1'), true, pg_temp.w(50)) = '{"state": "accepted", "xp": 20}', 'suderinta');
SELECT pg_temp.ok((pg_temp.m(pg_temp.i('m1'))).scheduled_time = pg_temp.w(50) AND (pg_temp.m(pg_temp.i('m1'))).agreed, 'laikas įrašytas');
RESET ROLE;
SELECT pg_temp.ok(public.qort_player_busy(pg_temp.i('a1'), pg_temp.w(50), NULL), 'laikas užimtas ir kitiems mačams');
SELECT pg_temp.ok(NOT public.qort_player_busy(pg_temp.i('a1'), pg_temp.w(52), NULL), 'kitas laikas laisvas');
SET LOCAL ROLE authenticated;

-- 4. Atšaukimas: priežastis, 2 kartų riba.
SELECT pg_temp.login(pg_temp.i('a1'));
SELECT pg_temp.fails(format('SELECT public.rotation_cancel(%L, %L, %L)', pg_temp.i('m1'), 'x', pg_temp.w(50)), 'priežastį');
SELECT pg_temp.ok(public.rotation_cancel(pg_temp.i('m1'), 'illness', pg_temp.w(50)) ->> 'state' = 'cancelled', 'atšaukta');
SELECT pg_temp.ok((pg_temp.m(pg_temp.i('m1'))).scheduled_time IS NULL, 'laikas išvalytas');
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('a2'), 'match_cancelled') = 1, 'kiti sužino');
RESET ROLE;
UPDATE public.rotation_players SET cancels = 2 WHERE meeting_id = pg_temp.i('m1') AND user_id = pg_temp.i('a1');
UPDATE public.rotation_meetings SET scheduled_time = pg_temp.w(24), agreed = true WHERE id = pg_temp.i('m1');
SELECT public.qort_rotation_tick(); SELECT public.qort_rotation_tick();
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('a2'), 'match_reminder') = 1, 'priminimas vieną kartą');
SET LOCAL ROLE authenticated;
SELECT pg_temp.fails(format('SELECT public.rotation_cancel(%L, %L, %L)', pg_temp.i('m1'), 'travel', pg_temp.w(24)), '2 kartus');

-- 5. Organizatorius skiria laiką ir pakeičia žaidėją.
SELECT pg_temp.fails(format('SELECT public.rotation_schedule(%L, %L, %L)', pg_temp.i('m2'), pg_temp.w(30), 'A'), 'tik organizatorius');
SELECT pg_temp.login(pg_temp.i('owner'));
SELECT public.rotation_schedule(pg_temp.i('m2'), pg_temp.w(30), 'A 1');
INSERT INTO t_ids SELECT 'b' || x, pg_temp.seat(pg_temp.i('m2'), x) FROM generate_series(1, 4) x;
SELECT pg_temp.login(pg_temp.i('b1'));
SELECT pg_temp.fails(format('SELECT public.rotation_propose(%L, %L, %L)', pg_temp.i('m2'), pg_temp.w(48), 'SEB'), 'skiria organizatorius');
SELECT pg_temp.ok(public.rotation_cancel(pg_temp.i('m2'), 'illness', pg_temp.w(30)) ->> 'state' = 'reported', 'praneša organizatoriui');
SELECT pg_temp.fails(format('SELECT public.rotation_cancel(%L, %L, %L)', pg_temp.i('m2'), 'illness', pg_temp.w(30)), 'jau pranešta');
SELECT pg_temp.login(pg_temp.i('owner'));
SELECT pg_temp.fails(format('SELECT public.rotation_replace(%L, %L, %L)', pg_temp.i('m2'), pg_temp.i('b1'), pg_temp.i('late')), 'tik šio turnyro');
SELECT pg_temp.fails(format('SELECT public.rotation_replace(%L, %L, %L)', pg_temp.i('m2'), pg_temp.i('b1'), pg_temp.i('b2')), 'jau yra');
SELECT public.rotation_replace(pg_temp.i('m2'), pg_temp.i('b1'), pg_temp.i('a1'));
SELECT pg_temp.ok((pg_temp.m(pg_temp.i('m2'))).games::text NOT LIKE '%' || pg_temp.i('b1') || '%'
  AND (pg_temp.m(pg_temp.i('m2'))).games::text LIKE '%' || pg_temp.i('a1') || '%', 'mačuose pakeista');

-- 6. Rezultatas: tvirtina visi kiti, ginčas, organizatorius.
SELECT pg_temp.login(pg_temp.i('b1'));
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m2'), '[[16,8],[16,8],[16,8]]'), 'grupės žaidėjai');
SELECT pg_temp.login(pg_temp.i('a1'));
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m1'), '[[16,8]]'), 'neįvestas');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m1'), '[[16,-8],null,null]'), 'nuo 0 iki 99');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m1'), '[[0,0],null,null]'), 'tuščią');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m1'), '[null,null,null]'), 'bent vieno');
SELECT pg_temp.ok(public.rotation_submit(pg_temp.i('m1'), '[[16,8],[20,4],null]') ->> 'state' = 'waiting', 'laukia patvirtinimo');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.i('m1'), '[[1,8],[20,4],null]'), 'jau įvestas');
SELECT pg_temp.fails(format('SELECT public.rotation_confirm(%L)', pg_temp.i('m1')), 'nereikia');
SELECT pg_temp.login(pg_temp.i('a2'));
SELECT pg_temp.ok(public.rotation_confirm(pg_temp.i('m1')) ->> 'state' = 'waiting', 'vieno neužtenka');
SELECT pg_temp.login(pg_temp.i('a3'));
SELECT public.rotation_dispute(pg_temp.i('m1'), 'Antras mačas buvo 18:6');
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('owner'), 'match_dispute') = 1, 'ginčas organizatoriui');
SELECT pg_temp.ok(NOT public.rotation_state(pg_temp.i('t'))::text LIKE '%18:6%', 'priežasties kiti nemato');
SELECT pg_temp.login(pg_temp.i('owner'));
SELECT pg_temp.ok(public.rotation_state(pg_temp.i('t'))::text LIKE '%18:6%', 'organizatorius mato');
SELECT pg_temp.ok(public.rotation_submit(pg_temp.i('m1'), '[[16,8],[18,6],null]') ->> 'state' = 'completed', 'organizatorius nusprendžia');
RESET ROLE;
SELECT pg_temp.ok((SELECT games = 2 AND points = 34 AND average = 17 AND NOT enough AND place = 1
  FROM public.qort_rotation_table(pg_temp.i('t'), 'r') WHERE user_id = pg_temp.i('a1')), 'asmeniniai taškai');
SELECT pg_temp.ok((SELECT points = 22 FROM public.qort_rotation_table(pg_temp.i('t'), 'r') WHERE user_id = pg_temp.i('a2')), 'porininko taškai');
SET LOCAL ROLE authenticated;

-- 7. Nepatvirtinus laiku užskaitoma; baigus visus — antras ratas, vėluojantis įtraukiamas.
SELECT public.rotation_submit(pg_temp.i('m2'), '[[10,9],[8,9],[7,7]]');
SELECT pg_temp.login(pg_temp.seat(pg_temp.i('m3'), 1));
SELECT public.rotation_submit(pg_temp.i('m3'), '[[24,0],[24,0],[24,0]]');
RESET ROLE;
INSERT INTO public.tournament_participants (tournament_id, user_id, team_name) VALUES (pg_temp.i('t'), pg_temp.i('late'), 'Vėluoja');
SELECT public.qort_rotation_tick();
SELECT pg_temp.ok((pg_temp.m(pg_temp.i('m3'))).status = 'waiting', 'dar laukia');
UPDATE public.rotation_meetings SET confirm_until = now() - interval '1 minute' WHERE id = pg_temp.i('m3');
SELECT public.qort_rotation_tick();
SELECT pg_temp.ok((pg_temp.m(pg_temp.i('m3'))).status = 'completed', 'užskaityta');
SELECT pg_temp.ok((SELECT count(*) = 3 AND max(jsonb_array_length(games)) = 5 FROM public.rotation_meetings
  WHERE tournament_id = pg_temp.i('t') AND round = 2), '13 žaidėjų: 5, 4, 4');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM public.rotation_players p JOIN public.rotation_meetings m ON m.id = p.meeting_id
  WHERE m.tournament_id = pg_temp.i('t') AND m.round = 2 AND p.user_id = pg_temp.i('late')), 'vėluojantis žaidžia');

-- 8. Praėjus terminui — finalinis ratas; nesužaistą galima sužaisti vėliau.
UPDATE public.rotation_meetings SET deadline = (now() AT TIME ZONE 'Europe/Vilnius')::date + 1 WHERE tournament_id = pg_temp.i('t') AND round = 2;
SELECT public.qort_rotation_deadlines(); SELECT public.qort_rotation_deadlines();
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('late'), 'match_deadline') = 1, 'priminimas apie terminą');
SELECT public.qort_rotation_tick();
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.rotation_meetings WHERE tournament_id = pg_temp.i('t') AND round = 3), 'terminas dar nepraėjo');
UPDATE public.rotation_meetings SET deadline = deadline - 5 WHERE tournament_id = pg_temp.i('t') AND round = 2;
CREATE TEMP TABLE t_top ON COMMIT DROP AS
  SELECT user_id FROM public.qort_rotation_table(pg_temp.i('t'), 'r') WHERE enough ORDER BY place, user_id LIMIT 4;
SELECT public.qort_rotation_tick();
SELECT pg_temp.ok((SELECT is_final AND jsonb_array_length(games) = 3 FROM public.rotation_meetings
  WHERE tournament_id = pg_temp.i('t') AND round = 3 AND num = 1), 'finalo ketvertas');
SELECT pg_temp.ok((SELECT count(*) FROM public.rotation_players p JOIN t_top USING (user_id)
  WHERE p.meeting_id = pg_temp.meeting(3, 1)) >= 3, 'finale – lyderiai');
SELECT pg_temp.ok((pg_temp.m(pg_temp.meeting(2, 1))).status = 'open', 'senas susitikimas dar atviras');
SELECT public.qort_rotation_tick();
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.rotation_meetings WHERE tournament_id = pg_temp.i('t') AND round = 4), 'ratų daugiau nebus');
SET LOCAL ROLE authenticated;
SELECT pg_temp.login(pg_temp.i('owner'));
SELECT pg_temp.ok(NOT public.rotation_next_round(pg_temp.i('t'), 'r'), 'po paskutinio rato nieko');
SELECT pg_temp.fails(format('SELECT public.rotation_start(%L, %L, false)', pg_temp.i('t'), 'r'), 'įvestų rezultatų');
SELECT public.rotation_submit(pg_temp.meeting(3, 1), '[[1,0],[1,0],[1,0]]');
SELECT pg_temp.ok(public.rotation_state(pg_temp.i('t')) -> 0 -> 'table' -> 0 ->> 'user_id' = pg_temp.seat(pg_temp.meeting(3, 1), 1)::text, 'nugalėtoją lemia finalas');
SELECT pg_temp.login(pg_temp.i('p2'));
SELECT pg_temp.ok(jsonb_array_length(public.my_rotation_meetings()) >= 1, 'mano susitikimai');

SELECT pg_temp.fails(format('SELECT public.rotation_reset(%L)', pg_temp.i('t')), 'tik organizatorius');

-- 9. Dalyvis neištrinamas, baigus RP neskiriami, likę susitikimai uždaromi.
SELECT pg_temp.fails(format('DELETE FROM public.tournament_participants WHERE tournament_id = %L AND user_id = %L', pg_temp.i('t'), pg_temp.i('p2')), 'jau prasidėjo');
SELECT pg_temp.login(pg_temp.i('owner'));
DO $$
DECLARE v jsonb; n integer := jsonb_array_length(public.rotation_state(pg_temp.i('t')) -> 0 -> 'table');
BEGIN
  SELECT public.finalize_tournament_results(pg_temp.i('t'), jsonb_agg(jsonb_build_object(
    'participant_id', p.id, 'final_place', x.place, 'group', '', 'earned_xp', 5))) INTO v
  FROM jsonb_to_recordset(public.rotation_state(pg_temp.i('t')) -> 0 -> 'table') x(user_id uuid, place int)
  JOIN public.tournament_participants p ON p.user_id = x.user_id AND p.tournament_id = pg_temp.i('t');
  PERFORM pg_temp.ok(v ->> 'success' = 'true' AND v ->> 'rp_total' = '0' AND v ->> 'awarded' = n::text, 'užbaigimas: ' || v::text);
  PERFORM pg_temp.ok((SELECT count(*) = n FROM public.tournament_participants WHERE tournament_id = pg_temp.i('t') AND final_place IS NOT NULL), 'vietos');
END$$;
SELECT pg_temp.ok((pg_temp.m(pg_temp.meeting(2, 1))).status = 'cancelled', 'likę uždaryti');
SELECT pg_temp.fails(format('SELECT public.rotation_submit(%L, %L)', pg_temp.meeting(3, 1), '[[1,0],[1,0],[1,0]]'), 'jau baigtas');

SELECT pg_temp.fails(format('SELECT public.rotation_reset(%L)', pg_temp.i('t')), 'jau baigtas');

-- 10. 100 dalyvių: poros nesikartoja ir greitai.
RESET ROLE;
DO $$
DECLARE t uuid := gen_random_uuid(); v_from timestamptz; v integer; n integer;
BEGIN
  INSERT INTO public.tournaments (id, name, sport, status, owner_id, max_participants, stages_config)
  VALUES (t, 'Šimtas', 'Tenisas', 'open', pg_temp.i('owner'), 300, jsonb_build_array(jsonb_build_object(
    'id','r','format','Rotating Partners (Besikeičiančios poros)','rotation_rounds',5,'rotation_final',false)));
  INSERT INTO public.tournament_participants (tournament_id, user_id, team_name)
  SELECT t, id, 'x' FROM public.profiles ORDER BY id LIMIT 100;
  GET DIAGNOSTICS n = ROW_COUNT;
  v_from := clock_timestamp();
  FOR v IN 1..4 LOOP PERFORM public.qort_rotation_draw(t, 'r', v); END LOOP;
  PERFORM pg_temp.ok(clock_timestamp() - v_from < interval '15 seconds', 'per lėta: ' || (clock_timestamp() - v_from));
  SELECT count(*) INTO v FROM (
    SELECT 1 FROM public.rotation_players a JOIN public.rotation_players b ON a.meeting_id = b.meeting_id AND a.user_id < b.user_id
    JOIN public.rotation_meetings m ON m.id = a.meeting_id WHERE m.tournament_id = t
    GROUP BY a.user_id, b.user_id HAVING count(*) > 1) q;
  PERFORM pg_temp.ok(v <= n / 10, 'kartojasi susitikusiųjų porų: ' || v || ' iš ' || n);
  RAISE WARNING 'n=% kartojasi=% laikas=%', n, v, clock_timestamp() - v_from;
END$$;

DO $$ BEGIN RAISE EXCEPTION 'ALL_TESTS_PASSED'; END $$;
