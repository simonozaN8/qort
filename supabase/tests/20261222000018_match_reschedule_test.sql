-- Mačo perkėlimas, atšaukimas ir priminimai. Leidžiama vienoje transakcijoje po
-- migracijos turinio (be jos BEGIN/COMMIT); pabaigoje viskas atšaukiama.
CREATE TEMP TABLE t_ids (k text PRIMARY KEY, id uuid) ON COMMIT DROP;
GRANT SELECT ON t_ids TO authenticated;
CREATE FUNCTION pg_temp.i(p text) RETURNS uuid LANGUAGE sql AS 'SELECT id FROM t_ids WHERE k = p';
CREATE FUNCTION pg_temp.login(p text) RETURNS void LANGUAGE sql AS
  $$SELECT set_config('request.jwt.claims', json_build_object('sub', pg_temp.i(p), 'role', 'authenticated')::text, true)$$;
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
CREATE FUNCTION pg_temp.m(p text) RETURNS public.matches LANGUAGE sql SECURITY DEFINER AS
  $$SELECT * FROM public.matches WHERE id = pg_temp.i(p)$$;
-- Paskutinio pranešimo tekstas (transakcijoje created_at vienodas, skiria clock).
CREATE FUNCTION pg_temp.last(p text, p_type text) RETURNS text LANGUAGE sql SECURITY DEFINER AS
  $$SELECT title || '|' || body FROM public.user_notifications WHERE user_id = pg_temp.i(p) AND type = p_type ORDER BY created_at DESC LIMIT 1$$;
CREATE FUNCTION pg_temp.cnt(p text, p_type text) RETURNS bigint LANGUAGE sql SECURITY DEFINER AS
  $$SELECT count(*) FROM public.user_notifications WHERE user_id = pg_temp.i(p) AND type = p_type AND payload ->> 'match_id' IN (SELECT id::text FROM t_ids)$$;
CREATE FUNCTION pg_temp.clear() RETURNS void LANGUAGE sql SECURITY DEFINER AS
  $$DELETE FROM public.user_notifications WHERE payload ->> 'match_id' IN (SELECT id::text FROM t_ids)$$;
CREATE FUNCTION pg_temp.w(p_hours numeric) RETURNS timestamptz LANGUAGE sql STABLE AS
  $$SELECT date_trunc('minute', now()) + p_hours * interval '1 hour'$$;
CREATE FUNCTION pg_temp.invite(p text, p_when timestamptz, p_place text) RETURNS jsonb LANGUAGE sql AS
  $$SELECT public.send_match_invites(ARRAY[pg_temp.i(p)], p_when, p_place)$$;

-- Kad pranešimų eilė būtų aiški vienoje transakcijoje.
CREATE FUNCTION pg_temp.stamp() RETURNS trigger LANGUAGE plpgsql AS
  $$BEGIN NEW.created_at := clock_timestamp(); RETURN NEW; END$$;
CREATE TRIGGER t_stamp BEFORE INSERT ON public.user_notifications FOR EACH ROW EXECUTE FUNCTION pg_temp.stamp();
GRANT EXECUTE ON FUNCTION pg_temp.stamp() TO PUBLIC;

DO $$
DECLARE u uuid[]; t uuid := gen_random_uuid(); tm uuid := gen_random_uuid();
BEGIN
  SELECT array_agg(id) INTO u FROM (
    SELECT p.id FROM public.profiles p JOIN auth.users a ON a.id = p.id
    WHERE NOT COALESCE(p.is_super_admin, false)
      AND NOT EXISTS (SELECT 1 FROM public.push_subscriptions s WHERE s.user_id = p.id)
      AND NOT EXISTS (SELECT 1 FROM public.matches q WHERE p.id IN (q.player1_id, q.player2_id)
                      AND q.status IN ('pending','scheduled','active') AND COALESCE(q.scheduled_time, q.match_date) IS NOT NULL)
    ORDER BY p.id LIMIT 6) x;
  PERFORM pg_temp.ok(cardinality(u) = 6, 'reikia 6 vartotojų');
  INSERT INTO t_ids VALUES ('a',u[1]),('b',u[2]),('c',u[3]),('d',u[4]),('e',u[5]),('owner',u[6]),('t',t),('team',tm);
  INSERT INTO t_ids SELECT x, gen_random_uuid() FROM unnest(ARRAY['ab','org','fr','lad','cd','ce','blitz']) x;
  INSERT INTO public.tournaments (id, name, sport, status, owner_id, format_code, max_participants, stages_config)
  VALUES (t, 'Perkėlimas', 'Tenisas', 'open', u[6], '1v1', 16, jsonb_build_array(
    jsonb_build_object('id','s1','format','Round Robin (Grupės)','end_date',to_char((now() AT TIME ZONE 'Europe/Vilnius')::date + 9,'YYYY-MM-DD'),'scheduling_type','Tik Žaidėjai (Patys tariasi)'),
    jsonb_build_object('id','s2','format','Round Robin (Grupės)','scheduling_type','Organizatorius (Veda viską)')));
  INSERT INTO public.tournament_participants (tournament_id, user_id, team_name)
  VALUES (t,u[1],'A'),(t,u[2],'B'),(t,u[3],'C'),(t,u[4],'D');
  INSERT INTO public.matches (id, tournament_id, player1_id, player2_id, status, stage, scheduled_time, match_date, location) VALUES
    (pg_temp.i('ab'),t,u[1],u[2],'pending','s1',NULL,NULL,NULL),
    (pg_temp.i('org'),t,u[1],u[2],'pending','s2',pg_temp.w(100),NULL,NULL),
    (pg_temp.i('fr'),NULL,u[1],u[2],'pending','playoff',NULL,pg_temp.w(200),'Parkas'),
    (pg_temp.i('lad'),t,u[3],u[4],'active','ladder',NULL,NULL,NULL);
END$$;

SET LOCAL ROLE authenticated;

-- 1. Susitaria, perkelia: kol nepriimta, galioja senas laikas.
SELECT pg_temp.login('a'); SELECT pg_temp.invite('ab', pg_temp.w(48), 'SEB 1');
SELECT pg_temp.login('b');
SELECT pg_temp.ok(public.answer_match_invite(pg_temp.i('ab'), true, pg_temp.w(48))->>'xp' = '20', 'priima');
SELECT pg_temp.ok((pg_temp.m('ab')).agreed_time = pg_temp.w(48), 'sutartas laikas');
SELECT pg_temp.ok(pg_temp.invite('ab', pg_temp.w(72), 'SEB 2') @> '{"sent":1,"xp":10}', 'B siūlo perkelti');
SELECT pg_temp.ok((pg_temp.m('ab')).scheduled_time = pg_temp.w(48) AND (pg_temp.m('ab')).location = 'SEB 1', 'galioja senas');
SELECT pg_temp.login('a');
SELECT pg_temp.ok(pg_temp.last('a','match_invite') LIKE 'Siūlo perkelti mačą|%vietoj%SEB 2%galioja senas laikas.', 'tekstas ' || pg_temp.last('a','match_invite'));
SELECT pg_temp.ok((public.my_match_invites()->0->>'current_time')::timestamptz = pg_temp.w(48), 'kortelėje senas laikas');
SELECT pg_temp.ok(public.answer_match_invite(pg_temp.i('ab'), false, pg_temp.w(72))->>'state' = 'rejected', 'atmeta');
SELECT pg_temp.ok((pg_temp.m('ab')).scheduled_time = pg_temp.w(48) AND pg_temp.last('b','match_invite_answer') LIKE '%Lieka sutartas laikas%', 'lieka senas');
SELECT pg_temp.login('b'); SELECT pg_temp.invite('ab', pg_temp.w(72), 'SEB 2');
SELECT pg_temp.login('a');
SELECT pg_temp.ok(public.answer_match_invite(pg_temp.i('ab'), true, pg_temp.w(72)) @> '{"state":"accepted","xp":20}', 'priima perkėlimą');
SELECT pg_temp.ok((pg_temp.m('ab')).scheduled_time = pg_temp.w(72) AND (pg_temp.m('ab')).agreed_time = pg_temp.w(72) AND (pg_temp.m('ab')).location = 'SEB 2'
  AND pg_temp.last('b','match_invite_answer') LIKE 'Mačas perkeltas|%', 'perkelta');
SELECT pg_temp.ok(pg_temp.invite('ab', pg_temp.w(24*12), 'X')->'skipped'->0->>'reason' = 'deadline', 'terminas galioja ir perkeliant');

-- 2. Vienas pats laiko nepakeičia.
SELECT pg_temp.fails(format('UPDATE public.matches SET scheduled_time=NULL, match_date=NULL, status=''pending'' WHERE id=%L', pg_temp.i('ab')), 'kvietimu');
SELECT pg_temp.fails(format('UPDATE public.matches SET agreed_time=scheduled_time WHERE id=%L', pg_temp.i('org')), 'kvietimu');
SELECT pg_temp.fails(format('UPDATE public.matches SET match_date=now() WHERE id=%L', pg_temp.i('fr')), 'kvietimu');

-- 3. Atšaukimas: priežastis, laikas, riba.
SELECT pg_temp.fails(format('SELECT public.cancel_match_time(%L,''tingiu'',%L)', pg_temp.i('ab'), pg_temp.w(72)), 'priežastį');
SELECT pg_temp.fails(format('SELECT public.cancel_match_time(%L,''illness'',%L)', pg_temp.i('ab'), pg_temp.w(48)), 'jau pakeistas');
SELECT pg_temp.fails(format('SELECT public.cancel_match_time(%L,''not_played'',%L)', pg_temp.i('ab'), pg_temp.w(72)), 'dar neatėjo');
SELECT pg_temp.login('c');
SELECT pg_temp.fails(format('SELECT public.cancel_match_time(%L,''illness'',%L)', pg_temp.i('ab'), pg_temp.w(72)), 'žaidėjas');
SELECT pg_temp.fails('SELECT count(*) FROM public.match_time_cancellations', 'permission denied');
SELECT pg_temp.fails('SELECT public.qort_send_match_reminders()', 'permission denied');
SELECT pg_temp.login('a');
SELECT pg_temp.ok(public.cancel_match_time(pg_temp.i('ab'), 'illness', pg_temp.w(72))->>'state' = 'cancelled', 'atšaukta');
SELECT pg_temp.ok((pg_temp.m('ab')).scheduled_time IS NULL AND (pg_temp.m('ab')).match_date IS NULL AND (pg_temp.m('ab')).status = 'pending' AND (pg_temp.m('ab')).location IS NULL, 'vėl nesuderintas');
SELECT pg_temp.ok(pg_temp.last('b','match_cancelled') LIKE 'Mačas atšauktas|%A negali žaisti%(liga). Suderinkite naują laiką iki %.', 'B sužino ' || pg_temp.last('b','match_cancelled'));
SELECT pg_temp.ok(pg_temp.cnt('owner','match_absence') = 0, 'ankstyvas organizatoriaus netrukdo');
-- Antras kartas likus mažiau nei parai, trečio nebėra.
SELECT pg_temp.invite('ab', pg_temp.w(20), 'SEB');
SELECT pg_temp.login('b'); SELECT public.answer_match_invite(pg_temp.i('ab'), true, pg_temp.w(20));
SELECT pg_temp.login('a');
SELECT pg_temp.ok(public.cancel_match_time(pg_temp.i('ab'), 'family', pg_temp.w(20))->>'state' = 'cancelled', 'antras');
SELECT pg_temp.ok(pg_temp.last('owner','match_absence') LIKE 'Mačas atšauktas paskutinę parą|%', 'organizatorius žino');
SELECT pg_temp.invite('ab', pg_temp.w(50), 'SEB');
SELECT pg_temp.login('b'); SELECT public.answer_match_invite(pg_temp.i('ab'), true, pg_temp.w(50));
SELECT pg_temp.login('a');
SELECT pg_temp.fails(format('SELECT public.cancel_match_time(%L,''other'',%L)', pg_temp.i('ab'), pg_temp.w(50)), '2 kartus');
SELECT pg_temp.ok(pg_temp.invite('ab', pg_temp.w(60), 'SEB')->>'sent' = '1', 'perkelti vis tiek galima');
SELECT pg_temp.login('b');
SELECT pg_temp.ok(public.cancel_match_time(pg_temp.i('ab'), 'travel', pg_temp.w(50))->>'state' = 'cancelled', 'B riba atskira');
SELECT pg_temp.ok(NOT (pg_temp.m('ab')).is_proposal_active, 'kvietimas uždarytas');

-- 4. Organizatoriaus laikas: tik pranešama, vieną kartą.
SELECT pg_temp.ok(pg_temp.invite('org', pg_temp.w(110), 'X')->'skipped'->0->>'reason' = 'has_time', 'org nekeičia');
SELECT pg_temp.ok(public.cancel_match_time(pg_temp.i('org'), 'illness', pg_temp.w(100))->>'state' = 'reported', 'pranešta');
SELECT pg_temp.ok((pg_temp.m('org')).scheduled_time = pg_temp.w(100) AND pg_temp.last('owner','match_absence') LIKE 'Dalyvis negali žaisti|%B – A%liga%', 'org laikas lieka');
SELECT pg_temp.fails(format('SELECT public.cancel_match_time(%L,''illness'',%L)', pg_temp.i('org'), pg_temp.w(100)), 'jau pranešta');
-- Organizatorius laiką keičia pats; toks laikas nebe žaidėjų.
SELECT pg_temp.login('owner');
UPDATE public.matches SET scheduled_time = pg_temp.w(105) WHERE id = pg_temp.i('org');
SELECT pg_temp.ok((pg_temp.m('org')).scheduled_time = pg_temp.w(105), 'organizatorius keičia');

-- 5. Draugiškas: perkelia ir atšaukia patys, be ribos ir be organizatoriaus.
SELECT pg_temp.login('a');
SELECT pg_temp.ok(pg_temp.invite('fr', pg_temp.w(210), 'Parkas 2') @> '{"sent":1,"xp":0}', 'draugišką perkelia');
SELECT pg_temp.login('b');
SELECT pg_temp.ok(public.answer_match_invite(pg_temp.i('fr'), true, pg_temp.w(210))->>'state' = 'accepted', 'draugiškas perkeltas');
SELECT pg_temp.ok(public.cancel_match_time(pg_temp.i('fr'), 'travel', pg_temp.w(210))->>'state' = 'cancelled' AND (pg_temp.m('fr')).status = 'pending', 'draugiškas atšauktas');
SELECT pg_temp.ok(pg_temp.last('a','match_cancelled') LIKE '%(kelionė). Suderinkite naują laiką.', 'be termino ' || pg_temp.last('a','match_cancelled'));

-- 6. Kopėčios: priimtas iššūkis lieka. Neįvykęs mačas.
SELECT pg_temp.login('c'); SELECT pg_temp.invite('lad', pg_temp.w(30), 'K');
SELECT pg_temp.login('d'); SELECT public.answer_match_invite(pg_temp.i('lad'), true, pg_temp.w(30));
SELECT public.cancel_match_time(pg_temp.i('lad'), 'other', pg_temp.w(30));
SELECT pg_temp.ok((pg_temp.m('lad')).status = 'active' AND (pg_temp.m('lad')).scheduled_time IS NULL, 'iššūkis lieka');
RESET ROLE;
UPDATE public.matches SET scheduled_time = pg_temp.w(-1), match_date = pg_temp.w(-1), agreed_time = pg_temp.w(-1) WHERE id = pg_temp.i('lad');
SET LOCAL ROLE authenticated;
SELECT pg_temp.fails(format('SELECT public.cancel_match_time(%L,''illness'',%L)', pg_temp.i('lad'), pg_temp.w(-1)), 'jau praėjo');
SELECT pg_temp.ok(public.cancel_match_time(pg_temp.i('lad'), 'not_played', pg_temp.w(-1))->>'state' = 'cancelled'
  AND pg_temp.last('c','match_cancelled') LIKE 'Mačas neįvyko|%', 'neįvyko');

-- 7. Priminimai.
RESET ROLE;
DO $$
BEGIN
  PERFORM pg_temp.clear();
  UPDATE public.matches SET scheduled_time = NULL, match_date = NULL WHERE id IN (pg_temp.i('ab'), pg_temp.i('fr'), pg_temp.i('lad'));
  INSERT INTO public.matches (id, tournament_id, player1_id, player2_id, status, stage, scheduled_time, location, match_details) VALUES
    (pg_temp.i('cd'),pg_temp.i('t'),pg_temp.i('c'),pg_temp.i('d'),'active','s1',now()+interval '23 hours 50 min','SEB 7','{}'),
    (pg_temp.i('ce'),NULL,pg_temp.i('c'),pg_temp.i('e'),'active','playoff',now()+interval '23 hours 58 min','X','{}'),
    (pg_temp.i('blitz'),NULL,pg_temp.i('a'),pg_temp.i('b'),'active','playoff',now()+interval '110 min','X','{"lobby_id":"x"}');
  PERFORM public.qort_send_match_reminders();
  PERFORM pg_temp.ok(pg_temp.cnt('c','match_reminder') = 1, 'C primenama tik apie pirmą dienos mačą');
  PERFORM pg_temp.ok(pg_temp.last('c','match_reminder') LIKE 'Mačas po paros|Turnyras „Perkėlimas“. %, SEB 7. Varžovas: D. Jei negalite%', pg_temp.last('c','match_reminder'));
  PERFORM pg_temp.ok(pg_temp.cnt('d','match_reminder') = 1 AND pg_temp.cnt('e','match_reminder') = 1 AND pg_temp.cnt('a','match_reminder') = 0, 'gavėjai, Blitz ne');
  PERFORM public.qort_send_match_reminders();
  PERFORM pg_temp.ok(pg_temp.cnt('d','match_reminder') = 1, 'nesikartoja');
  UPDATE public.matches SET scheduled_time = now()+interval '118 min' WHERE id = pg_temp.i('cd');
  PERFORM public.qort_send_match_reminders();
  PERFORM pg_temp.ok(pg_temp.last('d','match_reminder') LIKE 'Mačas po 2 valandų|%Varžovas: C.', pg_temp.last('d','match_reminder'));
  -- Ką tik sutartam po 10 val. niekas nesiunčiama.
  PERFORM pg_temp.clear();
  UPDATE public.matches SET scheduled_time = now()+interval '10 hours' WHERE id = pg_temp.i('cd');
  PERFORM public.qort_send_match_reminders();
  PERFORM pg_temp.ok(pg_temp.cnt('d','match_reminder') = 0, 'pavėluoto nėra');
  PERFORM pg_temp.ok((SELECT count(*) FROM cron.job WHERE jobname = 'qort_match_reminders') = 1, 'cron');
  RAISE EXCEPTION 'ALL_TESTS_PASSED';
END$$;
