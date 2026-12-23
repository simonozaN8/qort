-- Komandos narystės teisės. Leidžiama vienoje transakcijoje po migracijos turinio
-- (be jos BEGIN/COMMIT); pabaigoje viskas atšaukiama.
CREATE TEMP TABLE t_ids (k text PRIMARY KEY, id uuid) ON COMMIT DROP;
GRANT SELECT ON t_ids TO authenticated;
CREATE FUNCTION pg_temp.i(p text) RETURNS uuid LANGUAGE sql AS 'SELECT id FROM t_ids WHERE k = p';
CREATE FUNCTION pg_temp.login(p text) RETURNS void LANGUAGE sql AS
  $$SELECT set_config('request.jwt.claims', json_build_object('sub', pg_temp.i(p), 'role', 'authenticated')::text, true)$$;
CREATE FUNCTION pg_temp.ok(p boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS
  $$BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FAIL: %', p_msg; END IF; END$$;
-- Laukiama teisių klaidos (42501).
CREATE FUNCTION pg_temp.denied(p_sql text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN EXECUTE p_sql; EXCEPTION
    WHEN insufficient_privilege THEN RETURN;
    WHEN OTHERS THEN RAISE EXCEPTION 'FAIL: laukta teisių klaidos, gauta „%“: %', SQLERRM, p_sql;
  END;
  RAISE EXCEPTION 'FAIL: klaidos nebuvo: %', p_sql;
END$$;
-- Kiek eilučių pakeitė sakinys.
CREATE FUNCTION pg_temp.rows(p_sql text) RETURNS bigint LANGUAGE plpgsql AS
  $$DECLARE n bigint; BEGIN EXECUTE p_sql; GET DIAGNOSTICS n = ROW_COUNT; RETURN n; END$$;
CREATE FUNCTION pg_temp.join_as(p_user text, p_role text) RETURNS text LANGUAGE sql AS
  $$SELECT format('INSERT INTO public.team_members (team_id, user_id, role) VALUES (%L,%L,%L)',
                  pg_temp.i('team'), pg_temp.i(p_user), p_role)$$;
CREATE FUNCTION pg_temp.invite(p_user text, p_by text, p_status text) RETURNS text LANGUAGE sql AS
  $$SELECT format('INSERT INTO public.team_invitations (team_id, invited_user_id, invited_by, status) VALUES (%L,%L,%L,%L)',
                  pg_temp.i('team'), pg_temp.i(p_user), pg_temp.i(p_by), p_status)$$;
CREATE FUNCTION pg_temp.answer(p_user text, p_status text) RETURNS text LANGUAGE sql AS
  $$SELECT format('UPDATE public.team_invitations SET status=%L, responded_at=now() WHERE team_id=%L AND invited_user_id=%L',
                  p_status, pg_temp.i('team'), pg_temp.i(p_user))$$;

DO $$
DECLARE u uuid[];
BEGIN
  SELECT array_agg(id) INTO u FROM (
    SELECT p.id FROM public.profiles p JOIN auth.users a ON a.id = p.id
    WHERE NOT COALESCE(p.is_super_admin, false) ORDER BY p.id LIMIT 4) x;
  PERFORM pg_temp.ok(cardinality(u) = 4, 'reikia 4 vartotojų');
  INSERT INTO t_ids VALUES ('cap',u[1]),('inv',u[2]),('out',u[3]),('dec',u[4]),('team',gen_random_uuid());
END$$;
CREATE TEMP TABLE t_before ON COMMIT DROP AS SELECT * FROM public.team_members;

SET LOCAL ROLE authenticated;

-- 1. Kūrėjas sukuria komandą ir tampa jos nariu (create_team_screen).
SELECT pg_temp.login('cap');
INSERT INTO public.teams (id, name, sport, creator_id, format, players_on_court)
VALUES (pg_temp.i('team'), 'Narystė', 'Krepšinis', pg_temp.i('cap'), '3x3', 3);
SELECT pg_temp.ok(pg_temp.rows(pg_temp.join_as('cap','creator')) = 1, 'kūrėjas prisijungia');
SELECT pg_temp.denied(pg_temp.join_as('inv','member'));

-- 2. Kviečia tik kūrėjas, tik savo vardu ir tik laukiantį pakvietimą.
SELECT pg_temp.denied(pg_temp.invite('inv','cap','accepted'));
SELECT pg_temp.denied(pg_temp.invite('inv','out','pending'));
SELECT pg_temp.ok(pg_temp.rows(pg_temp.invite('inv','cap','pending')) = 1, 'kūrėjas kviečia');
SELECT pg_temp.ok(pg_temp.rows(pg_temp.invite('dec','cap','pending')) = 1, 'kūrėjas kviečia antrą');
SELECT pg_temp.ok(pg_temp.rows(pg_temp.answer('inv','accepted')) = 0, 'kūrėjas už pakviestąjį neatsako');
SELECT pg_temp.login('out');
SELECT pg_temp.denied(pg_temp.invite('out','out','pending'));
SELECT pg_temp.denied(pg_temp.invite('out','cap','pending'));
SELECT pg_temp.denied(pg_temp.join_as('out','member'));
SELECT pg_temp.denied(pg_temp.join_as('out','creator'));
SELECT pg_temp.ok(pg_temp.rows(pg_temp.answer('inv','accepted')) = 0, 'svetimo pakvietimo nekeičia');

-- 3. Pakviestasis: keičia tik atsakymą, tada prisijungia (abu atsakymo ekranai).
SELECT pg_temp.login('inv');
SELECT pg_temp.denied(pg_temp.join_as('inv','member'));
SELECT pg_temp.denied('UPDATE public.team_invitations SET team_id = gen_random_uuid()');
SELECT pg_temp.denied('UPDATE public.team_invitations SET invited_by = auth.uid()');
SELECT pg_temp.denied('UPDATE public.team_invitations SET invited_user_id = auth.uid()');
SELECT pg_temp.denied('UPDATE public.team_invitations SET created_at = now()');
SELECT pg_temp.denied(pg_temp.answer('inv','kitas'));
SELECT pg_temp.ok(pg_temp.rows(pg_temp.answer('inv','accepted')) = 1, 'priima');
SELECT pg_temp.ok(pg_temp.rows(pg_temp.join_as('inv','creator')) = 1, 'pakviestasis prisijungia');
SELECT pg_temp.ok((SELECT role FROM public.team_members WHERE team_id=pg_temp.i('team') AND user_id=pg_temp.i('inv')) = 'member', 'rolę nustato bazė');
SELECT pg_temp.denied('UPDATE public.team_members SET role = ''creator'' WHERE user_id = auth.uid()');
SELECT pg_temp.denied(pg_temp.invite('out','inv','pending'));

-- 4. Atmetęs neprisijungia ir atsakymo nebekeičia.
SELECT pg_temp.login('dec');
SELECT pg_temp.ok(pg_temp.rows(pg_temp.answer('dec','declined')) = 1, 'atmeta');
SELECT pg_temp.ok(pg_temp.rows(pg_temp.answer('dec','accepted')) = 0, 'atsakymas galutinis');
SELECT pg_temp.denied(pg_temp.join_as('dec','member'));

-- 5. Kūrėjas pašalina narį; grįžti galima tik su nauju pakvietimu.
SELECT pg_temp.login('cap');
SELECT pg_temp.ok((SELECT role FROM public.team_members WHERE team_id=pg_temp.i('team') AND user_id=pg_temp.i('cap')) = 'creator', 'kūrėjo rolė');
SELECT pg_temp.ok(pg_temp.rows(format('DELETE FROM public.team_members WHERE team_id=%L AND user_id=%L', pg_temp.i('team'), pg_temp.i('inv'))) = 1, 'pašalina');
SELECT pg_temp.login('inv');
SELECT pg_temp.denied(pg_temp.join_as('inv','member'));
SELECT pg_temp.login('cap');
SELECT pg_temp.ok(pg_temp.rows(pg_temp.invite('inv','cap','pending')) = 1, 'kviečia iš naujo');
SELECT pg_temp.login('inv');
SELECT pg_temp.ok(pg_temp.rows(pg_temp.answer('inv','accepted')) = 1, 'priima iš naujo');
SELECT pg_temp.ok(pg_temp.rows(pg_temp.join_as('inv','member')) = 1, 'grįžta');
SELECT pg_temp.ok(pg_temp.rows(format('DELETE FROM public.team_members WHERE team_id=%L AND user_id=auth.uid()', pg_temp.i('team'))) = 1, 'išeina pats');
SELECT pg_temp.denied(pg_temp.join_as('inv','member'));

-- 6. Komandos trynimas veikia; esami nariai nepaliesti.
SELECT pg_temp.login('cap');
SELECT pg_temp.ok(pg_temp.rows(pg_temp.invite('inv','cap','pending')) = 1, 'paskutinis pakvietimas');
SELECT pg_temp.ok(pg_temp.rows(format('DELETE FROM public.teams WHERE id=%L', pg_temp.i('team'))) = 1, 'komanda ištrinama');
RESET ROLE;
DO $$
BEGIN
  PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.team_invitations WHERE team_id = pg_temp.i('team')), 'pakvietimų nelieka');
  PERFORM pg_temp.ok(NOT EXISTS ((TABLE t_before EXCEPT TABLE public.team_members) UNION ALL (TABLE public.team_members EXCEPT TABLE t_before)), 'esami nariai');
  RAISE EXCEPTION 'ALL_TESTS_PASSED';
END$$;
