-- Mačo laiko kvietimai. Leidžiama vienoje transakcijoje po migracijos turinio
-- (be jos BEGIN/COMMIT); pabaigoje viskas atšaukiama.
CREATE TEMP TABLE t_ids (k text PRIMARY KEY, id uuid) ON COMMIT DROP;
GRANT SELECT ON t_ids TO authenticated;
CREATE FUNCTION pg_temp.i(p text) RETURNS uuid LANGUAGE sql AS 'SELECT id FROM t_ids WHERE k = p';
CREATE FUNCTION pg_temp.login(p text) RETURNS void LANGUAGE sql AS
  $$SELECT set_config('request.jwt.claims', json_build_object('sub', pg_temp.i(p), 'role', 'authenticated')::text, true)$$;
CREATE FUNCTION pg_temp.ok(p boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS
  $$BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FAIL: %', p_msg; END IF; END$$;
-- Laukiama klaidos, kurios tekste yra p_like.
CREATE FUNCTION pg_temp.fails(p_sql text, p_like text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN EXECUTE p_sql; EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE '%' || p_like || '%' THEN RETURN; END IF;
    RAISE EXCEPTION 'FAIL: laukta „%“, gauta „%“', p_like, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL: klaidos nebuvo: %', p_sql;
END$$;

DO $$
DECLARE
  u uuid[];
  t uuid := gen_random_uuid();
  t2 uuid := gen_random_uuid();
  tm uuid := gen_random_uuid();
  d text := to_char((now() AT TIME ZONE 'Europe/Vilnius')::date + 3, 'YYYY-MM-DD');
BEGIN
  SELECT array_agg(id) INTO u FROM (
    SELECT p.id FROM public.profiles p JOIN auth.users a ON a.id = p.id
    WHERE NOT COALESCE(p.is_super_admin, false)
      AND NOT EXISTS (SELECT 1 FROM public.push_subscriptions s WHERE s.user_id = p.id)
    ORDER BY p.id LIMIT 8) x;
  PERFORM pg_temp.ok(cardinality(u) = 8, 'reikia 8 vartotojų');
  INSERT INTO t_ids VALUES ('a',u[1]),('b',u[2]),('c',u[3]),('d',u[4]),('e',u[5]),
    ('f',u[6]),('g',u[7]),('owner',u[8]),('t',t),('t2',t2),('team',tm);
  INSERT INTO public.tournaments (id, name, sport, status, owner_id, format_code, max_participants, stages_config)
  VALUES (t, 'Kvietimai', 'Tenisas', 'open', u[8], '1v1', 16, jsonb_build_array(
            jsonb_build_object('id','s1','format','Round Robin (Grupės)','end_date',d,'scheduling_type','Tik Žaidėjai (Patys tariasi)'),
            jsonb_build_object('id','s2','format','Round Robin (Grupės)','scheduling_type','Organizatorius (Veda viską)'))),
         (t2, 'Komandos', 'Krepšinis', 'open', u[8], '3x3', 16, jsonb_build_array(
            jsonb_build_object('id','s1','format','Round Robin (Grupės)','end_date',d)));
  UPDATE public.tournaments SET min_rp = NULL, max_rp = NULL WHERE id = t2;
  INSERT INTO public.tournament_participants (tournament_id, user_id, team_name)
  VALUES (t,u[1],'A'),(t,u[2],'B'),(t,u[3],'C'),(t,u[4],'D');
  INSERT INTO t_ids SELECT x, gen_random_uuid() FROM unnest(ARRAY['ab','ac','ad','bc','org','team1','team2']) x;
  INSERT INTO public.matches (id, tournament_id, player1_id, player2_id, status, stage) VALUES
    (pg_temp.i('ab'),t,u[1],u[2],'pending','s1'), (pg_temp.i('ac'),t,u[3],u[1],'pending','s1'),
    (pg_temp.i('ad'),t,u[1],u[4],'pending','s1'), (pg_temp.i('bc'),t,u[2],u[3],'pending','s1'),
    (pg_temp.i('org'),t,u[1],u[2],'pending','s2');
  -- Komanda: kapitonas b, nariai c d e (pakviesti), g be pakvietimo.
  INSERT INTO public.teams (id, name, sport, creator_id, format, players_on_court)
  VALUES (tm, 'Komanda', 'Krepšinis', u[2], '3x3', 3);
  INSERT INTO public.team_members (team_id, user_id, role) VALUES
    (tm,u[2],'creator'),(tm,u[3],'member'),(tm,u[4],'member'),(tm,u[5],'member'),(tm,u[7],'member');
  INSERT INTO public.team_invitations (team_id, invited_user_id, invited_by, status)
  SELECT tm, x, u[2], 'accepted' FROM unnest(ARRAY[u[3],u[4],u[5]]) x;
END$$;

CREATE FUNCTION pg_temp.w(p_days int, p_hour int) RETURNS timestamptz LANGUAGE sql STABLE AS
 $$SELECT (((now() AT TIME ZONE 'Europe/Vilnius')::date + p_days) + make_time(p_hour,0,0)) AT TIME ZONE 'Europe/Vilnius'$$;
CREATE FUNCTION pg_temp.n(p text, p_type text) RETURNS bigint LANGUAGE sql SECURITY DEFINER AS
 $$SELECT count(*) FROM public.user_notifications WHERE user_id = pg_temp.i(p) AND type = p_type AND read_at IS NULL$$;

-- 1. A kviečia tris iš karto; organizatoriaus mačas praleidžiamas.
SET LOCAL ROLE authenticated;
SELECT pg_temp.login('a');
DO $$
DECLARE r jsonb;
BEGIN
  PERFORM pg_temp.fails($q$SELECT public.send_match_invites(ARRAY[pg_temp.i('ab')], now() - interval '1 hour', 'X')$q$, 'ateityje');
  PERFORM pg_temp.fails($q$SELECT public.send_match_invites(ARRAY[pg_temp.i('ab')], pg_temp.w(1,18), ' ')$q$, 'aikštelę');
  r := public.send_match_invites(ARRAY[pg_temp.i('ab')], pg_temp.w(4,18), 'SEB');
  PERFORM pg_temp.ok(r->>'sent' = '0' AND r->'skipped'->0->>'reason' = 'deadline', 'po termino negalima ' || r::text);
  r := public.send_match_invites(ARRAY[pg_temp.i('ab'),pg_temp.i('ac'),pg_temp.i('ad'),pg_temp.i('bc'),pg_temp.i('org')], pg_temp.w(1,18), 'SEB 3');
  PERFORM pg_temp.ok(r->>'sent' = '3' AND r->>'xp' = '30', 'trys kvietimai ' || r::text);
  PERFORM pg_temp.ok(r->'skipped' @> '[{"reason":"organizer"},{"reason":"not_player"}]', 'praleisti ' || r::text);
  r := public.send_match_invites(ARRAY[pg_temp.i('ab')], pg_temp.w(1,18), 'SEB 4');
  PERFORM pg_temp.ok(r->>'sent' = '1' AND r->>'xp' = '0', 'XP tik kartą ' || r::text);
  PERFORM pg_temp.ok(jsonb_array_length(public.my_match_invites()) = 0, 'savo kvietimų negauna');
  PERFORM pg_temp.fails(format('SELECT public.answer_match_invite(%L,true,%L)', pg_temp.i('ab'), pg_temp.w(1,18)), 'ne jums');
  PERFORM pg_temp.fails(format('UPDATE public.matches SET proposer_id=%L, is_proposal_active=true, proposed_date=now()+interval ''1 day'' WHERE id=%L', pg_temp.i('b'), pg_temp.i('ab')), 'savo vardu');
  PERFORM pg_temp.fails('SELECT count(*) FROM public.match_invite_votes', 'permission denied');
  PERFORM pg_temp.fails('SELECT public.qort_send_deadline_reminders()', 'permission denied');
END$$;

-- 2. B priima: C ir D kvietimai atšaukiami.
SELECT pg_temp.login('b');
DO $$
DECLARE r jsonb; m public.matches;
BEGIN
  r := public.my_match_invites();
  PERFORM pg_temp.ok(jsonb_array_length(r) = 1 AND r->0->>'opponent_name' = 'A' AND (r->0->>'can_decide')::boolean
    AND r->0->>'needed' = '1' AND r->0->>'proposed_location' = 'SEB 4', 'B sąrašas ' || r::text);
  PERFORM pg_temp.ok(pg_temp.n('b','match_invite') = 1, 'senas B pranešimas paslėptas');
  PERFORM pg_temp.fails(format('SELECT public.answer_match_invite(%L,true,%L)', pg_temp.i('ab'), pg_temp.w(1,17)), 'nebegalioja');
  r := public.answer_match_invite(pg_temp.i('ab'), true, pg_temp.w(1,18));
  PERFORM pg_temp.ok(r->>'state' = 'accepted' AND r->>'xp' = '20', 'priimta ' || r::text);
  SELECT * INTO m FROM public.matches WHERE id = pg_temp.i('ab');
  PERFORM pg_temp.ok(m.status = 'active' AND m.scheduled_time = pg_temp.w(1,18) AND m.location = 'SEB 4' AND NOT m.is_proposal_active, 'mačo laikas');
  PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.matches WHERE id IN (pg_temp.i('ac'),pg_temp.i('ad')) AND is_proposal_active), 'kiti atšaukti');
  PERFORM pg_temp.ok(pg_temp.n('c','match_invite') = 0 AND pg_temp.n('c','match_invite_answer') = 1, 'C sužino, kad užimta');
  PERFORM pg_temp.ok(pg_temp.n('a','match_invite_answer') = 1 AND pg_temp.n('b','match_invite') = 0, 'A sužino');
  PERFORM pg_temp.fails(format('SELECT public.answer_match_invite(%L,true,%L)', pg_temp.i('ab'), pg_temp.w(1,18)), 'nebegalioja');
  -- B tuo metu užimtas.
  r := public.send_match_invites(ARRAY[pg_temp.i('bc')], pg_temp.w(1,18) + interval '30 min', 'X');
  PERFORM pg_temp.ok(r->'skipped'->0->>'reason' = 'busy', 'užimtas ' || r::text);
  r := public.send_match_invites(ARRAY[pg_temp.i('ab')], pg_temp.w(2,18), 'X');
  -- Nuo 20261222000018 suderintą mačą galima siūlyti perkelti.
  PERFORM pg_temp.ok(r->>'sent' = '1', 'siūlo perkelti ' || r::text);
END$$;

-- 3. C atmeta, siūlo kitą; A priimti užimtu laiku negali.
SELECT pg_temp.login('c');
DO $$
DECLARE r jsonb;
BEGIN
  r := public.send_match_invites(ARRAY[pg_temp.i('ac')], pg_temp.w(1,18), 'Y');
  PERFORM pg_temp.ok(r->>'sent' = '1', 'C siūlo ' || r::text);
END$$;
SELECT pg_temp.login('a');
DO $$
DECLARE r jsonb;
BEGIN
  PERFORM pg_temp.fails(format('SELECT public.answer_match_invite(%L,true,%L)', pg_temp.i('ac'), pg_temp.w(1,18)), 'jau turite');
  r := public.answer_match_invite(pg_temp.i('ac'), false, pg_temp.w(1,18));
  PERFORM pg_temp.ok(r->>'state' = 'rejected' AND r->>'xp' = '0', 'atmesta ' || r::text);
  PERFORM pg_temp.ok(pg_temp.n('c','match_invite_answer') = 2, 'C sužino apie atmetimą');
  -- Rezultatą galima įvesti ir toliau patvirtina varžovas.
  UPDATE public.matches SET status='played_waiting', score_p1='2', score_p2='0' WHERE id=pg_temp.i('ab');
  PERFORM pg_temp.ok((SELECT status='played_waiting' FROM public.matches WHERE id=pg_temp.i('ab')), 'rezultatas');
END$$;

-- 4. Komanda registruojasi; team_id pats žmogus pakeisti negali.
SELECT pg_temp.login('b');
DO $$
DECLARE r jsonb;
BEGIN
  r := public.register_for_tournament(p_tournament_id => pg_temp.i('t2'), p_team_name => 'Komanda', p_division => NULL, p_team_id => pg_temp.i('team'));
  PERFORM pg_temp.ok((r->>'success')::boolean, 'komandos registracija ' || r::text);
END$$;
SELECT pg_temp.login('c');
DO $$
DECLARE r jsonb;
BEGIN
  r := public.register_for_tournament(p_tournament_id => pg_temp.i('t2'), p_team_id => pg_temp.i('team'));
  PERFORM pg_temp.ok(r->>'error' = 'team_already_registered', 'antrą kartą ' || r::text);
END$$;
SELECT pg_temp.login('a');
DO $$
DECLARE r jsonb;
BEGIN
  r := public.register_for_tournament(p_tournament_id => pg_temp.i('t2'), p_team_id => pg_temp.i('team'));
  PERFORM pg_temp.ok(r->>'error' = 'not_team_member', 'svetima komanda ' || r::text);
  r := public.register_for_tournament(p_tournament_id => pg_temp.i('t2'), p_team_name => 'Varžovai', p_division => NULL);
  PERFORM pg_temp.ok((r->>'success')::boolean, 'senas kvietimas be komandos ' || r::text);
  UPDATE public.tournament_participants SET team_id = pg_temp.i('team') WHERE tournament_id = pg_temp.i('t2') AND user_id = auth.uid();
  PERFORM pg_temp.ok((SELECT team_id IS NULL FROM public.tournament_participants WHERE tournament_id = pg_temp.i('t2') AND user_id = auth.uid()), 'team_id apsaugotas');
END$$;
RESET ROLE;
INSERT INTO public.matches (id, tournament_id, player1_id, player2_id, status, stage) VALUES
  (pg_temp.i('team1'),pg_temp.i('t2'),pg_temp.i('a'),pg_temp.i('b'),'pending','s1'),
  (pg_temp.i('team2'),pg_temp.i('t2'),pg_temp.i('b'),pg_temp.i('a'),'pending','s1');
SET LOCAL ROLE authenticated;
SELECT public.send_match_invites(ARRAY[pg_temp.i('team1')], pg_temp.w(2,12), 'Salė');

-- Balsuoja nariai: reikia 3 iš 4; narys be pakvietimo (g) nebalsuoja.
SELECT pg_temp.login('g');
SELECT pg_temp.fails(format('SELECT public.answer_match_invite(%L,true,%L)', pg_temp.i('team1'), pg_temp.w(2,12)), 'ne jums');
SELECT pg_temp.ok(public.my_match_invites() = '[]', 'g kvietimo nemato');
SELECT pg_temp.login('c');
DO $$
DECLARE r jsonb := public.my_match_invites()->0;
BEGIN
  PERFORM pg_temp.ok(r->>'needed'='3' AND r->>'roster'='4' AND NOT (r->>'can_decide')::boolean AND r->'my_vote'='null', 'c mato ' || r::text);
  r := public.answer_match_invite(pg_temp.i('team1'), true, pg_temp.w(2,12));
  PERFORM pg_temp.ok(r->>'state'='waiting' AND r->>'yes'='1', 'c balsas ' || r::text);
  PERFORM pg_temp.ok((public.my_match_invites()->0->>'my_vote')::boolean, 'balsas matomas');
END$$;
SELECT pg_temp.login('d');
SELECT pg_temp.ok(public.answer_match_invite(pg_temp.i('team1'), true, pg_temp.w(2,12))->>'state'='waiting','d');
SELECT pg_temp.login('e');
SELECT pg_temp.ok(public.answer_match_invite(pg_temp.i('team1'), true, pg_temp.w(2,12)) @> '{"state":"accepted","xp":20}','e užbaigia');
SELECT pg_temp.ok(pg_temp.n('b','match_invite_answer') = 1, 'kapitonas sužino');

-- Atmetimas, kai sudėties nebesurinks, ir kapitono sprendimas.
SELECT pg_temp.login('a');
SELECT pg_temp.ok(public.send_match_invites(ARRAY[pg_temp.i('team2')], pg_temp.w(3,12), 'Salė')->>'sent'='1','antras');
SELECT pg_temp.login('c');
SELECT pg_temp.ok(public.answer_match_invite(pg_temp.i('team2'), false, pg_temp.w(3,12))->>'state'='waiting','1 ne');
SELECT pg_temp.login('d');
SELECT pg_temp.ok(public.answer_match_invite(pg_temp.i('team2'), false, pg_temp.w(3,12))->>'state'='rejected','2 ne');
SELECT pg_temp.login('a');
SELECT pg_temp.ok(public.send_match_invites(ARRAY[pg_temp.i('team2')], pg_temp.w(3,14), 'Salė')->>'sent'='1','trečias');
SELECT pg_temp.login('b');
SELECT pg_temp.ok(public.answer_match_invite(pg_temp.i('team2'), true, pg_temp.w(3,14))->>'state'='accepted','kapitonas iš karto');

-- 5. Priminimas: likus 3 dienoms, vieną kartą, tik nesuderintiems.
RESET ROLE;
DO $$
BEGIN
  PERFORM public.qort_send_deadline_reminders();
  PERFORM pg_temp.ok(pg_temp.n('c','match_deadline') = 1 AND pg_temp.n('d','match_deadline') = 1, 'priminimas');
  PERFORM pg_temp.ok((SELECT body LIKE '%mačų: 2.%' FROM public.user_notifications WHERE user_id=pg_temp.i('c') AND type='match_deadline'), 'mačų skaičius');
  PERFORM pg_temp.ok(public.qort_send_deadline_reminders() = 0, 'antrą kartą nesiunčia');
  PERFORM pg_temp.ok((SELECT count(*) FROM cron.job WHERE jobname='qort_deadline_reminders') = 1, 'cron');
  RAISE EXCEPTION 'ALL_TESTS_PASSED';
END$$;
