-- Testai migracijai 20261222000010_tournament_integrity.sql. NIEKO NEIŠSAUGO:
-- baigiasi klaida 'ALL_TESTS_PASSED'. Paleidimas:
--   supabase/tests/run_tournament_integrity_test.sh
CREATE TEMP TABLE qt (k text PRIMARY KEY, id uuid) ON COMMIT DROP;
GRANT ALL ON qt TO authenticated;
INSERT INTO qt
SELECT 'u' || row_number() OVER (ORDER BY p.id), p.id
FROM public.profiles p JOIN auth.users au ON au.id = p.id
WHERE NOT COALESCE(p.is_super_admin, false) AND NOT COALESCE(p.is_admin, false)
  AND lower(COALESCE(p.role, '')) NOT IN ('admin', 'superadmin')
ORDER BY p.id LIMIT 6;
INSERT INTO qt SELECT k, gen_random_uuid() FROM unnest(ARRAY['e','t','t2','t3','m']) k;
INSERT INTO qt SELECT 's', id FROM public.profiles WHERE is_super_admin LIMIT 1;

CREATE FUNCTION pg_temp.q(p_key text) RETURNS uuid LANGUAGE sql AS
$$ SELECT id FROM qt WHERE k = p_key $$;
CREATE FUNCTION pg_temp.login(p_key text) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
    json_build_object('sub', pg_temp.q(p_key), 'role', 'authenticated')::text, true) $$;
CREATE FUNCTION pg_temp.expect_denied(p_sql text, p_label text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN EXECUTE p_sql;
  EXCEPTION WHEN insufficient_privilege THEN RETURN;
  END;
  RAISE EXCEPTION 'FAIL: % — turėjo būti atmesta', p_label;
END $$;
CREATE FUNCTION pg_temp.ok(p_ok boolean, p_label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL: %', p_label; END IF; END $$;
-- Piramidė kaip tekstas nuo 1 vietos: 'u2,u3,u4,u5'.
CREATE FUNCTION pg_temp.ladder() RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(q.k, ',' ORDER BY p.ladder_position)
  FROM public.tournament_participants p JOIN qt q ON q.id = p.user_id AND q.k LIKE 'u%'
  WHERE p.tournament_id = pg_temp.q('t') $$;

INSERT INTO public.events (id, name, sport, owner_id, approval_status, status)
VALUES (pg_temp.q('e'), 'QT', 'Tenisas', pg_temp.q('u1'), 'approved', 'open');
INSERT INTO public.tournaments (id, name, sport, owner_id, event_id, status, finished_at)
VALUES (pg_temp.q('t'), 'QT', 'Tenisas', pg_temp.q('u1'), pg_temp.q('e'), 'in_progress', NULL),
       (pg_temp.q('t2'), 'QT2', 'Tenisas', pg_temp.q('u1'), pg_temp.q('e'), 'finished', now()),
       (pg_temp.q('t3'), 'QT3', 'Tenisas', pg_temp.q('u1'), pg_temp.q('e'), 'open', NULL);
INSERT INTO public.tournament_participants (tournament_id, user_id, status, ladder_position)
SELECT pg_temp.q('t'), pg_temp.q('u' || i), 'active', i - 1 FROM generate_series(2, 5) i;
INSERT INTO public.tournament_participants (tournament_id, user_id, status, final_place)
VALUES (pg_temp.q('t2'), pg_temp.q('u2'), 'active', 1);

-- u4 (3 vieta) meta iššūkį u2 (1 vieta) ir laimi.
INSERT INTO public.matches (id, tournament_id, stage, round, match_num, player1_id, player2_id, status, score_p1, score_p2)
VALUES (pg_temp.q('m'), pg_temp.q('t'), 'ladder', 0, 0, pg_temp.q('u4'), pg_temp.q('u2'), 'played_waiting', '2', '0');

SELECT pg_temp.login('u2');
SET LOCAL ROLE authenticated;
DO $$ BEGIN
  UPDATE public.matches SET status = 'completed', winner_id = pg_temp.q('u4') WHERE id = pg_temp.q('m');
  PERFORM pg_temp.ok(pg_temp.ladder() = 'u4,u3,u2,u5', 'iššūkio laimėtojas užima vietą: ' || pg_temp.ladder());
  UPDATE public.matches SET venue_name = 'x' WHERE id = pg_temp.q('m');
  PERFORM pg_temp.ok(pg_temp.ladder() = 'u4,u3,u2,u5', 'pakartotinis UPDATE nieko nekeičia');

  UPDATE public.tournament_participants SET ladder_position = 1, manual_rank = 1, is_injured = true
  WHERE tournament_id = pg_temp.q('t') AND user_id = auth.uid();
  PERFORM pg_temp.ok((SELECT ladder_position = 3 AND manual_rank IS NULL AND is_injured IS NOT TRUE
    FROM public.tournament_participants WHERE tournament_id = pg_temp.q('t') AND user_id = auth.uid()),
    'dalyvis pats pasikeitė vietą');

  PERFORM pg_temp.expect_denied(format('DELETE FROM public.tournament_participants WHERE tournament_id = %L AND user_id = %L', pg_temp.q('t2'), auth.uid()), 'išėjimas iš baigto turnyro');
  PERFORM pg_temp.expect_denied(format('DELETE FROM public.tournament_participants WHERE tournament_id = %L AND user_id = %L', pg_temp.q('t'), auth.uid()), 'išėjimas turint mačų');
  PERFORM pg_temp.expect_denied(format('SELECT public.award_tournament_medal(%L, %L, 1, ''x'')', auth.uid(), pg_temp.q('t')), 'medalis pačiam sau');
END $$;
RESET ROLE;

SELECT pg_temp.login('u1');
SET LOCAL ROLE authenticated;
DO $$ BEGIN
  -- Rezultatas pataisytas: vietos grįžta.
  UPDATE public.matches SET winner_id = pg_temp.q('u2') WHERE id = pg_temp.q('m');
  PERFORM pg_temp.ok(pg_temp.ladder() = 'u2,u3,u4,u5', 'pataisytas rezultatas: ' || pg_temp.ladder());
  -- Aukščiau stovinčiojo pergalė nieko nekeičia.
  INSERT INTO public.matches (tournament_id, stage, round, match_num, player1_id, player2_id, status)
  VALUES (pg_temp.q('t'), 'ladder', 0, 0, pg_temp.q('u5'), pg_temp.q('u3'), 'pending');
  UPDATE public.matches SET status = 'completed', winner_id = pg_temp.q('u3')
  WHERE tournament_id = pg_temp.q('t') AND player1_id = pg_temp.q('u5');
  PERFORM pg_temp.ok(pg_temp.ladder() = 'u2,u3,u4,u5', 'apginta vieta');

  PERFORM pg_temp.expect_denied(format('DELETE FROM public.tournaments WHERE id = %L', pg_temp.q('t')), 'turnyro su dalyviais trynimas');
  PERFORM pg_temp.expect_denied(format('DELETE FROM public.events WHERE id = %L', pg_temp.q('e')), 'renginio su dalyviais trynimas');
  DELETE FROM public.tournaments WHERE id = pg_temp.q('t3');
  PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.tournaments WHERE id = pg_temp.q('t3')), 'tuščio turnyro trynimas');
END $$;
RESET ROLE;

-- Prieš prasidedant dalyvis gali išeiti; adminas trina kaip anksčiau.
INSERT INTO public.tournament_participants (tournament_id, user_id, status)
VALUES (pg_temp.q('t'), pg_temp.q('u6'), 'active');
SELECT pg_temp.login('u6');
SET LOCAL ROLE authenticated;
DELETE FROM public.tournament_participants WHERE tournament_id = pg_temp.q('t') AND user_id = pg_temp.q('u6');
RESET ROLE;
DO $$ BEGIN
  PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.tournament_participants
    WHERE tournament_id = pg_temp.q('t') AND user_id = pg_temp.q('u6')), 'išėjimas prieš pradžią');
END $$;
SELECT pg_temp.login('s');
SET LOCAL ROLE authenticated;
DELETE FROM public.events WHERE id = pg_temp.q('e');
RESET ROLE;
DO $$ BEGIN
  PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.events WHERE id = pg_temp.q('e')), 'admino trynimas');
  RAISE EXCEPTION 'ALL_TESTS_PASSED';
END $$;
