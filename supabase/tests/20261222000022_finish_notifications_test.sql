-- Pranešimai apie turnyro pabaigą. Leidžiama vienoje transakcijoje po migracijos turinio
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

CREATE FUNCTION pg_temp.body(p_user uuid, p_type text) RETURNS text LANGUAGE sql SECURITY DEFINER AS
  $$SELECT string_agg(title || ' | ' || body, ' || ' ORDER BY title) FROM public.user_notifications
    WHERE user_id = p_user AND type = p_type AND payload ->> 'tournament_id' = pg_temp.i('t')::text$$;
-- Mačas; trigeriai išjungti, kad testas galėtų nustatyti laiką atgal.
CREATE FUNCTION pg_temp.add(p_stage text, a text, b text, p_status text) RETURNS uuid LANGUAGE sql AS $$
  INSERT INTO public.matches (tournament_id, stage, player1_id, player2_id, status, winner_id, updated_at)
  VALUES (pg_temp.i('t'), p_stage, pg_temp.i(a), pg_temp.i(b), p_status,
          CASE WHEN p_status = 'completed' THEN pg_temp.i(a) END, now() - interval '10 minutes') RETURNING id$$;

DO $$
DECLARE u uuid[]; t uuid := gen_random_uuid(); tm uuid := gen_random_uuid();
BEGIN
  SELECT array_agg(id) INTO u FROM (
    SELECT p.id FROM public.profiles p JOIN auth.users a ON a.id = p.id
    WHERE NOT COALESCE(p.is_super_admin, false) AND NOT COALESCE(p.is_admin, false)
      AND NOT EXISTS (SELECT 1 FROM public.push_subscriptions s WHERE s.user_id = p.id)
    ORDER BY p.id LIMIT 8) x;
  INSERT INTO t_ids VALUES ('t', t), ('owner', u[8]), ('mate', u[6]), ('guest', u[7]);
  INSERT INTO t_ids SELECT 'p' || x, u[x] FROM generate_series(1, 5) x;
  INSERT INTO public.tournaments (id, name, sport, status, owner_id, format_code, max_participants, stages_config)
  VALUES (t, 'Pabaiga', 'Tenisas', 'open', u[8], '1v1', 300, '[
    {"id":"g","name":"Grupės","format":"Round Robin (Grupės)","division":"Visi","advance_to":"f","drop_to":"none"},
    {"id":"f","name":"Finalas","format":"Single Elimination","division":"Visi","advance_to":"none","drop_to":"none"}]');
  INSERT INTO public.tournament_participants (tournament_id, user_id, team_name)
  SELECT t, u[x], 'Ž' || x FROM generate_series(1, 5) x;
END$$;
SET LOCAL session_replication_role = replica;

-- 1. Kol žaidžiama, organizatorius nežadinamas.
INSERT INTO t_ids SELECT 'g1', pg_temp.add('g', 'p1', 'p2', 'completed');
INSERT INTO t_ids SELECT 'g2', pg_temp.add('g', 'p3', 'p4', 'active');
SELECT public.qort_notify_stage_done();
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('owner'), 'tournament_progress') = 0, 'dar žaidžiama');

-- 2. Ką tik baigtas dar palaukiamas, vėliau pranešama vieną kartą.
UPDATE public.matches SET status = 'completed', updated_at = now() WHERE id = pg_temp.i('g2');
SELECT public.qort_notify_stage_done();
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('owner'), 'tournament_progress') = 0, 'ką tik baigta');
UPDATE public.matches SET updated_at = now() - interval '4 minutes' WHERE id = pg_temp.i('g2');
SELECT public.qort_notify_stage_done();
SELECT public.qort_notify_stage_done();
SELECT pg_temp.ok(pg_temp.body(pg_temp.i('owner'), 'tournament_progress') =
  'Etapas sužaistas | Turnyras „Pabaiga“. Etapo „Grupės“ mačai baigti. Valdymo pulte perduokite dalyvius toliau.',
  'etapas: ' || COALESCE(pg_temp.body(pg_temp.i('owner'), 'tournament_progress'), '-'));

-- 3. Finalas: BYE ir tuščia vieta netrukdo, pranešama, kad galima užbaigti.
INSERT INTO t_ids SELECT 'f1', pg_temp.add('f', 'p1', 'p3', 'active');
INSERT INTO public.matches (tournament_id, stage, player1_id, status) VALUES (pg_temp.i('t'), 'f', pg_temp.i('p2'), 'pending');
SELECT public.qort_notify_stage_done();
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('owner'), 'tournament_progress') = 1, 'finalas dar žaidžiamas');
UPDATE public.matches SET status = 'completed' WHERE id = pg_temp.i('f1');
SELECT public.qort_notify_stage_done();
SELECT public.qort_notify_stage_done();
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('owner'), 'tournament_progress') = 2
  AND pg_temp.body(pg_temp.i('owner'), 'tournament_progress') LIKE '%Visi mačai sužaisti | Turnyras „Pabaiga“. Valdymo pulte peržiūrėkite vietas ir užbaikite turnyrą.',
  'pabaiga: ' || pg_temp.body(pg_temp.i('owner'), 'tournament_progress'));
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('p1'), 'tournament_progress') = 0, 'dalyviui nesiunčiama');

-- 4. Piramidė: kol nesibaigė laikas, tyla.
UPDATE public.tournaments SET stages_config = '[{"id":"l","name":"Piramidė","format":"Ladder (Piramidė)","advance_to":"none","end_date":"2999-01-01"}]' WHERE id = pg_temp.i('t');
UPDATE public.matches SET stage = 'ladder' WHERE tournament_id = pg_temp.i('t');
DELETE FROM public.user_notifications WHERE user_id = pg_temp.i('owner') AND type = 'tournament_progress';
SELECT public.qort_notify_stage_done();
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('owner'), 'tournament_progress') = 0, 'piramidė vyksta');
UPDATE public.tournaments SET stages_config = jsonb_set(stages_config, '{0,end_date}', '"2020-01-01"') WHERE id = pg_temp.i('t');
SELECT public.qort_notify_stage_done();
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('owner'), 'tournament_progress') = 1, 'piramidės laikas baigėsi');

-- 5. Besikeičiančios poros: tik po paskutinio rato.
DELETE FROM public.user_notifications WHERE user_id = pg_temp.i('owner') AND type = 'tournament_progress';
DELETE FROM public.matches WHERE tournament_id = pg_temp.i('t');
UPDATE public.tournaments SET stages_config = '[{"id":"r","name":"Poros","format":"Rotating Partners","rotation_rounds":2}]' WHERE id = pg_temp.i('t');
INSERT INTO public.rotation_meetings (tournament_id, stage, round, num, deadline, status, completed_at, games)
VALUES (pg_temp.i('t'), 'r', 1, 1, current_date, 'completed', now() - interval '1 hour', '[]');
SELECT public.qort_notify_stage_done();
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('owner'), 'tournament_progress') = 0, 'dar ne paskutinis ratas');
INSERT INTO public.rotation_meetings (tournament_id, stage, round, num, deadline, status, completed_at, games)
VALUES (pg_temp.i('t'), 'r', 2, 1, current_date, 'completed', now() - interval '1 hour', '[]');
SELECT public.qort_notify_stage_done();
SELECT pg_temp.ok(pg_temp.body(pg_temp.i('owner'), 'tournament_progress') LIKE 'Visi mačai sužaisti%', 'poros baigtos');

-- 6. Užbaigus kiekvienas gauna savo vietą; ir komandos narys, bet ne pašalinis.
DELETE FROM public.rotation_meetings WHERE tournament_id = pg_temp.i('t');
UPDATE public.tournaments SET stages_config = '[{"id":"g","name":"G","format":"Round Robin"}]' WHERE id = pg_temp.i('t');
SELECT pg_temp.add('g', 'p1', 'p2', 'completed'), pg_temp.add('g', 'p1', 'p3', 'completed'),
       pg_temp.add('g', 'p2', 'p3', 'completed'), pg_temp.add('g', 'p3', 'p4', 'completed');
INSERT INTO t_ids VALUES ('team', gen_random_uuid());
INSERT INTO public.teams (id, name, creator_id, sport) VALUES (pg_temp.i('team'), 'Komanda', pg_temp.i('p2'), 'Tenisas');
INSERT INTO public.team_members (team_id, user_id) VALUES (pg_temp.i('team'), pg_temp.i('mate')), (pg_temp.i('team'), pg_temp.i('guest'));
INSERT INTO public.team_invitations (team_id, invited_user_id, invited_by, status)
VALUES (pg_temp.i('team'), pg_temp.i('mate'), pg_temp.i('p2'), 'accepted'), (pg_temp.i('team'), pg_temp.i('guest'), pg_temp.i('p2'), 'pending');
UPDATE public.tournament_participants SET team_id = pg_temp.i('team') WHERE tournament_id = pg_temp.i('t') AND user_id = pg_temp.i('p2');
SET LOCAL session_replication_role = origin;
SET LOCAL ROLE authenticated;
SELECT pg_temp.login(pg_temp.i('owner'));
SELECT pg_temp.fails('SELECT public.qort_notify_stage_done()', 'permission denied');
SELECT pg_temp.ok((public.finalize_tournament_results(pg_temp.i('t'), (
  SELECT jsonb_agg(jsonb_build_object('participant_id', id, 'final_place', substr(team_name, 2)::int))
  FROM public.tournament_participants WHERE tournament_id = pg_temp.i('t'))) ->> 'success')::boolean, 'užbaigta');
RESET ROLE;
SELECT pg_temp.ok(pg_temp.body(pg_temp.i('p1'), 'tournament_finished') ~
  '^Sveikiname! 1 vieta \| Turnyras „Pabaiga“ baigtas. Jūs užėmėte 1 vietą. Gavote \d+ RP.$', 'p1: ' || pg_temp.body(pg_temp.i('p1'), 'tournament_finished'));
SELECT pg_temp.ok(pg_temp.body(pg_temp.i('p2'), 'tournament_finished') LIKE '%Jūsų komanda užėmė 2 vietą. Gavote%', 'p2');
SELECT pg_temp.ok(pg_temp.body(pg_temp.i('mate'), 'tournament_finished') LIKE '%Jūsų komanda užėmė 2 vietą.', 'narys');
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('guest'), 'tournament_finished') = 0, 'nepriėmęs kvietimo');
SELECT pg_temp.ok(pg_temp.body(pg_temp.i('p4'), 'tournament_finished') LIKE 'Turnyras baigtas%4 vietą.%', 'p4: ' || pg_temp.body(pg_temp.i('p4'), 'tournament_finished'));
SELECT pg_temp.ok(pg_temp.body(pg_temp.i('p5'), 'tournament_finished') LIKE '%vieta neskirta.', 'p5');
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('owner'), 'tournament_finished') = 0, 'organizatorius');
UPDATE public.tournaments SET name = 'Pabaiga 2' WHERE id = pg_temp.i('t');
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('p1'), 'tournament_finished') = 1, 'tik kartą');
SELECT public.qort_notify_stage_done();
SELECT pg_temp.ok(pg_temp.notes(pg_temp.i('owner'), 'tournament_progress') = 1, 'užbaigus nebeprimenama');

-- 7. Keli divizionai: prie vietos rašomas ir jis.
SET LOCAL session_replication_role = replica;
UPDATE public.tournaments SET finished_at = NULL, status = 'open' WHERE id = pg_temp.i('t');
UPDATE public.tournament_participants SET division = 'A' WHERE tournament_id = pg_temp.i('t') AND user_id = pg_temp.i('p4');
DELETE FROM public.user_notifications WHERE payload ->> 'tournament_id' = pg_temp.i('t')::text;
SET LOCAL session_replication_role = origin;
UPDATE public.tournaments SET finished_at = now(), status = 'finished' WHERE id = pg_temp.i('t');
SELECT pg_temp.ok(pg_temp.body(pg_temp.i('p4'), 'tournament_finished') LIKE '%4 vietą (A).%', 'divizionas');

DO $$ BEGIN RAISE EXCEPTION 'ALL_TESTS_PASSED'; END $$;
