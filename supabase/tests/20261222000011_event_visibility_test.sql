-- Testai migracijai 20261222000011_event_visibility.sql. NIEKO NEIŠSAUGO:
-- baigiasi klaida 'ALL_TESTS_PASSED'. Paleidimas:
--   supabase/tests/run_event_visibility_test.sh
CREATE TEMP TABLE qt (k text PRIMARY KEY, id uuid) ON COMMIT DROP;
GRANT ALL ON qt TO authenticated;
INSERT INTO qt
SELECT (ARRAY['own','link','part','out'])[row_number() OVER (ORDER BY p.id)], p.id
FROM public.profiles p JOIN auth.users au ON au.id = p.id
WHERE NOT COALESCE(p.is_super_admin, false) AND NOT COALESCE(p.is_admin, false)
  AND lower(COALESCE(p.role, '')) NOT IN ('admin', 'superadmin')
ORDER BY p.id LIMIT 4;
INSERT INTO qt SELECT 'su', id FROM public.profiles WHERE is_super_admin LIMIT 1;
-- p = privatus, d = juodraštis, o = viešas; t* — jų turnyrai.
INSERT INTO qt SELECT k, gen_random_uuid() FROM unnest(ARRAY['p','d','o','tp','td','to']) k;

CREATE FUNCTION pg_temp.q(p_key text) RETURNS uuid LANGUAGE sql AS
$$ SELECT id FROM qt WHERE k = p_key $$;
CREATE FUNCTION pg_temp.login(p_key text) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
    json_build_object('sub', pg_temp.q(p_key), 'role', 'authenticated')::text, true) $$;
CREATE FUNCTION pg_temp.ok(p_ok boolean, p_label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN IF p_ok IS NOT TRUE THEN RAISE EXCEPTION 'FAIL: %', p_label; END IF; END $$;
-- Ką mato prisijungęs vartotojas: E renginys, T turnyras, F srautas, K kaina,
-- R rėmėjas, C pokalbis.
CREATE FUNCTION pg_temp.sees(e text) RETURNS text LANGUAGE sql AS $$
  SELECT concat(
    CASE WHEN EXISTS (SELECT 1 FROM public.events WHERE id = pg_temp.q(e)) THEN 'E' END,
    CASE WHEN EXISTS (SELECT 1 FROM public.tournaments WHERE id = pg_temp.q('t' || e)) THEN 'T' END,
    CASE WHEN EXISTS (SELECT 1 FROM public.feed_posts WHERE event_id = pg_temp.q(e)) THEN 'F' END,
    CASE WHEN EXISTS (SELECT 1 FROM public.pricing_tiers WHERE event_id = pg_temp.q(e)) THEN 'K' END,
    CASE WHEN EXISTS (SELECT 1 FROM public.event_sponsors WHERE event_id = pg_temp.q(e)) THEN 'R' END,
    CASE WHEN EXISTS (SELECT 1 FROM public.tournament_chat WHERE tournament_id = pg_temp.q('t' || e)) THEN 'C' END) $$;
CREATE FUNCTION pg_temp.expect(e text, want text, who text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN PERFORM pg_temp.ok(pg_temp.sees(e) = want, format('%s / %s: %s, laukta %s', who, e, pg_temp.sees(e), want)); END $$;

INSERT INTO public.events (id, name, sport, owner_id, approval_status, status, is_private)
SELECT pg_temp.q(k), 'QT ' || k, 'Tenisas', pg_temp.q('own'),
       CASE k WHEN 'd' THEN 'draft' ELSE 'approved' END, 'open', k = 'p'
FROM unnest(ARRAY['p','d','o']) k;
INSERT INTO public.tournaments (id, name, sport, owner_id, event_id, status)
SELECT pg_temp.q('t' || k), 'QT ' || k, 'Tenisas', pg_temp.q('own'), pg_temp.q(k), 'open'
FROM unnest(ARRAY['p','d','o']) k;
INSERT INTO public.pricing_tiers (event_id, name, price) SELECT pg_temp.q(k), 'x', 1 FROM unnest(ARRAY['p','d','o']) k;
INSERT INTO public.event_sponsors (event_id, logo_url) SELECT pg_temp.q(k), 'x' FROM unnest(ARRAY['p','d','o']) k;
INSERT INTO public.tournament_chat (tournament_id, user_id, message) SELECT pg_temp.q('t' || k), pg_temp.q('own'), 'x' FROM unnest(ARRAY['p','d','o']) k;
-- Trigeris kiekvienam sukuria srauto įrašą.
INSERT INTO public.tournament_participants (tournament_id, user_id, status)
SELECT pg_temp.q('t' || k), pg_temp.q('part'), 'active' FROM unnest(ARRAY['p','d','o']) k;

SELECT pg_temp.login('out'); SET LOCAL ROLE authenticated;
DO $$ BEGIN
  PERFORM pg_temp.expect('o', 'ETFKRC', 'pašalinis');
  PERFORM pg_temp.expect('p', '', 'pašalinis');
  PERFORM pg_temp.expect('d', '', 'pašalinis');
  PERFORM pg_temp.ok(EXISTS (SELECT 1 FROM public.feed_posts WHERE event_id IS NULL), 'kiti srauto įrašai dingo');
  BEGIN
    PERFORM public.register_for_tournament(pg_temp.q('tp'), 'x', NULL);
    INSERT INTO public.event_access VALUES (pg_temp.q('p'), auth.uid());
    RAISE EXCEPTION 'FAIL: pats susikūrė prieigą';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  PERFORM pg_temp.ok(NOT public.open_event_link(pg_temp.q('d')), 'juodraštis per nuorodą');
  PERFORM pg_temp.expect('d', '', 'pašalinis po nuorodos');
  PERFORM pg_temp.ok(public.open_event_link(pg_temp.q('o')), 'viešas per nuorodą');
  PERFORM pg_temp.ok(NOT public.open_event_link(gen_random_uuid()), 'nesamas renginys');
END $$;
RESET ROLE;
-- Trigeris: be pakvietimo registracija neįmanoma net serverio funkcija.
DO $$ BEGIN
  INSERT INTO public.tournament_participants (tournament_id, user_id) VALUES (pg_temp.q('tp'), pg_temp.q('out'));
  RAISE EXCEPTION 'FAIL: registracija į privatų be pakvietimo';
EXCEPTION WHEN insufficient_privilege THEN NULL; END $$;
DO $$ BEGIN PERFORM pg_temp.ok((SELECT count(*) = 0 FROM public.event_access), 'viešam prieigos įrašų nereikia'); END $$;

SELECT pg_temp.login('link'); SET LOCAL ROLE authenticated;
DO $$ BEGIN
  PERFORM pg_temp.expect('p', '', 'pakviestas prieš nuorodą');
  PERFORM pg_temp.ok(public.open_event_link(pg_temp.q('p')) AND public.open_event_link(pg_temp.q('p')), 'nuoroda');
  PERFORM pg_temp.expect('p', 'ETFKRC', 'pakviestas');
END $$;
RESET ROLE;
INSERT INTO public.tournament_participants (tournament_id, user_id) VALUES (pg_temp.q('tp'), pg_temp.q('link'));

SELECT pg_temp.login('part'); SET LOCAL ROLE authenticated;
DO $$ BEGIN PERFORM pg_temp.expect('p', 'ETFKRC', 'dalyvis'); PERFORM pg_temp.expect('d', '', 'dalyvis'); END $$;
RESET ROLE;

SELECT pg_temp.login('own'); SET LOCAL ROLE authenticated;
DO $$ BEGIN
  PERFORM pg_temp.expect('p', 'ETFKRC', 'savininkas');
  PERFORM pg_temp.expect('d', 'ETKRC', 'savininkas');
END $$;
RESET ROLE;

SELECT pg_temp.login('su'); SET LOCAL ROLE authenticated;
DO $$ BEGIN
  PERFORM pg_temp.expect('p', 'ETFKRC', 'super adminas');
  PERFORM pg_temp.expect('d', 'ETKRC', 'super adminas');
  DELETE FROM public.tournaments WHERE event_id IN (pg_temp.q('p'), pg_temp.q('o'));
  DELETE FROM public.events WHERE id IN (pg_temp.q('p'), pg_temp.q('o'));
END $$;
RESET ROLE;
DO $$ BEGIN
  PERFORM pg_temp.ok((SELECT count(*) FROM public.feed_posts WHERE data ->> 'tournament_name' = 'QT p') = 0, 'ištrinto privataus renginio srautas liko');
  PERFORM pg_temp.ok((SELECT count(*) FROM public.feed_posts WHERE data ->> 'tournament_name' = 'QT o') = 1, 'viešo renginio srautas dingo');
  RAISE EXCEPTION 'ALL_TESTS_PASSED';
END $$;
