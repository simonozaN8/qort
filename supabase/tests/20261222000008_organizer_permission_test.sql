-- Testai migracijai 20261222000008_organizer_permission.sql. NIEKO NEIŠSAUGO:
-- baigiasi klaida 'ALL_TESTS_PASSED'. Paleidimas:
--   supabase/tests/run_organizer_permission_test.sh
DO $$
DECLARE u uuid[];
BEGIN
  SELECT array_agg(id) INTO u FROM (
    SELECT p.id FROM public.profiles p JOIN auth.users au ON au.id = p.id
    WHERE NOT COALESCE(p.is_super_admin, false) AND NOT COALESCE(p.is_admin, false)
      AND lower(COALESCE(p.role, '')) NOT IN ('admin', 'superadmin')
    ORDER BY p.id LIMIT 2) x;
  PERFORM set_config('qt.o', u[1]::text, true);
  PERFORM set_config('qt.x', u[2]::text, true);
  PERFORM set_config('qt.s', (SELECT id::text FROM public.profiles WHERE is_super_admin LIMIT 1), true);
  INSERT INTO public.partner_codes (code, partner_name, is_active) VALUES ('QT-TEST-CODE', 'QT', true);
END $$;

CREATE FUNCTION pg_temp.expect_denied(p_sql text, p_label text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN EXECUTE p_sql;
  EXCEPTION WHEN insufficient_privilege THEN RETURN;
  END;
  RAISE EXCEPTION 'FAIL: % — turėjo būti atmesta', p_label;
END $$;
CREATE FUNCTION pg_temp.login(p_key text) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
    json_build_object('sub', current_setting(p_key), 'role', 'authenticated')::text, true);
$$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_denied(text, text), pg_temp.login(text) TO authenticated;

-- 1. Be teisės
SELECT pg_temp.login('qt.o');
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  IF public.qort_caller_can_organize() THEN RAISE EXCEPTION 'FAIL: turi teisę be suteikimo'; END IF;
  PERFORM pg_temp.expect_denied(format('INSERT INTO public.events (name, sport, owner_id) VALUES (''QT'', ''Tenisas'', %L)', auth.uid()), 'renginys be teisės');
  PERFORM pg_temp.expect_denied(format('INSERT INTO public.tournaments (name, sport, owner_id, status) VALUES (''QT'', ''Tenisas'', %L, ''open'')', auth.uid()), 'turnyras be teisės');
  PERFORM pg_temp.expect_denied(format('SELECT public.set_organizer_permission(%L, true)', auth.uid()), 'pats sau suteikia teisę');
  PERFORM pg_temp.expect_denied(format('INSERT INTO public.organizer_permissions (user_id) VALUES (%L)', auth.uid()), 'tiesioginis teisės įrašas');
  PERFORM pg_temp.expect_denied('SELECT * FROM public.list_organizer_candidates(''a'')', 'vartotojų sąrašas ne adminui');
END $$;
RESET ROLE;

-- 2. Super adminas suteikia; pats kuria kaip anksčiau
SELECT pg_temp.login('qt.s');
SET LOCAL ROLE authenticated;
DO $$
DECLARE v_e public.events; v_rp int;
BEGIN
  PERFORM public.set_organizer_permission(current_setting('qt.o')::uuid, true);
  PERFORM public.set_organizer_permission(current_setting('qt.o')::uuid, true);
  IF NOT EXISTS (SELECT 1 FROM public.list_organizer_candidates() l
                 WHERE l.user_id = current_setting('qt.o')::uuid AND l.can_organize) THEN
    RAISE EXCEPTION 'FAIL: suteikta teisė nematoma sąraše';
  END IF;
  PERFORM * FROM public.list_organizer_candidates('a');
  INSERT INTO public.events (name, sport, owner_id, approval_status, payment_status)
  VALUES ('QT admin', 'Tenisas', auth.uid(), 'approved', 'confirmed') RETURNING * INTO v_e;
  INSERT INTO public.tournaments (name, sport, owner_id, event_id, status, rp_value)
  VALUES ('QT admin', 'Tenisas', auth.uid(), v_e.id, 'open', 500) RETURNING rp_value INTO v_rp;
  IF v_e.approval_status <> 'approved' OR v_e.payment_status <> 'confirmed' OR v_rp <> 500 THEN
    RAISE EXCEPTION 'FAIL: super admino kūrimas pakito';
  END IF;
  PERFORM set_config('qt.ae', v_e.id::text, true);
END $$;
RESET ROLE;

-- 3. Organizatorius su teise
SELECT pg_temp.login('qt.o');
SET LOCAL ROLE authenticated;
DO $$
DECLARE v_e public.events; v_t public.tournaments; v_r public.events;
BEGIN
  INSERT INTO public.events (name, sport, owner_id, approval_status, payment_status, status)
  VALUES ('QT org', 'Tenisas', auth.uid(), 'approved', 'confirmed', 'open') RETURNING * INTO v_e;
  IF v_e.approval_status <> 'draft' OR v_e.payment_status <> 'unpaid' THEN
    RAISE EXCEPTION 'FAIL: organizatorius pats pasitvirtino kurdamas';
  END IF;
  INSERT INTO public.events (name, sport, owner_id, payment_status, partner_code_used)
  VALUES ('QT kodas', 'Tenisas', auth.uid(), 'confirmed', 'qt-test-code') RETURNING * INTO v_r;
  IF v_r.payment_status <> 'confirmed' THEN RAISE EXCEPTION 'FAIL: partnerio kodas neįskaitytas'; END IF;
  INSERT INTO public.events (name, sport, owner_id, payment_status, partner_code_used)
  VALUES ('QT blogas', 'Tenisas', auth.uid(), 'confirmed', 'NETIKRAS') RETURNING * INTO v_r;
  IF v_r.payment_status <> 'unpaid' THEN RAISE EXCEPTION 'FAIL: netikras kodas įskaitytas'; END IF;

  INSERT INTO public.tournaments (name, sport, owner_id, event_id, status, rp_value)
  VALUES ('QT org', 'Tenisas', auth.uid(), v_e.id, 'draft', 99999) RETURNING * INTO v_t;
  IF v_t.rp_value <> 0 THEN RAISE EXCEPTION 'FAIL: organizatorius nustatė RP fondą'; END IF;
  PERFORM pg_temp.expect_denied(format('INSERT INTO public.tournaments (name, sport, owner_id, event_id) VALUES (''QT'', ''Tenisas'', %L, %L)', auth.uid(), current_setting('qt.ae')), 'turnyras svetimame renginyje');
  PERFORM pg_temp.expect_denied(format('UPDATE public.events SET approval_status = ''approved'' WHERE id = %L', v_e.id), 'pats pasitvirtina');
  PERFORM pg_temp.expect_denied(format('UPDATE public.events SET payment_status = ''confirmed'' WHERE id = %L', v_e.id), 'pats pasižymi apmokėjimą');

  UPDATE public.events SET description = 'pakeista' WHERE id = v_e.id;
  IF NOT FOUND THEN RAISE EXCEPTION 'FAIL: organizatorius neredaguoja savo renginio'; END IF;

  IF public.publish_event(v_e.id) <> 'approved' THEN RAISE EXCEPTION 'FAIL: nepaskelbta iškart'; END IF;
  SELECT * INTO v_r FROM public.events WHERE id = v_e.id;
  SELECT * INTO v_t FROM public.tournaments WHERE id = v_t.id;
  IF v_r.approval_status <> 'approved' OR v_r.payment_status <> 'unpaid' OR v_t.status <> 'open' THEN
    RAISE EXCEPTION 'FAIL: skelbimo būsena % % %', v_r.approval_status, v_r.payment_status, v_t.status;
  END IF;
  UPDATE public.tournaments SET rp_value = 99999, status = 'in_progress' WHERE id = v_t.id RETURNING * INTO v_t;
  IF v_t.rp_value <> 0 OR v_t.status <> 'in_progress' THEN RAISE EXCEPTION 'FAIL: turnyro UPDATE'; END IF;
  PERFORM set_config('qt.e', v_e.id::text, true);
  PERFORM set_config('qt.t', v_t.id::text, true);
END $$;
RESET ROLE;

-- 4. Pašalinis neskelbia; atmestas renginys grįžta peržiūrai
SELECT pg_temp.login('qt.x');
SET LOCAL ROLE authenticated;
DO $$ BEGIN
  PERFORM pg_temp.expect_denied(format('SELECT public.publish_event(%L)', current_setting('qt.e')), 'pašalinis skelbia');
END $$;
RESET ROLE;
UPDATE public.events SET approval_status = 'rejected' WHERE id = current_setting('qt.e')::uuid;
SELECT pg_temp.login('qt.o');
SET LOCAL ROLE authenticated;
DO $$ BEGIN
  IF public.publish_event(current_setting('qt.e')::uuid) <> 'pending' THEN
    RAISE EXCEPTION 'FAIL: atmestas renginys paskelbtas be peržiūros'; END IF;
END $$;
RESET ROLE;

-- 5. Adminas patvirtina (EventApprovalService.approveEvent) ir atima teisę
SELECT pg_temp.login('qt.s');
SET LOCAL ROLE authenticated;
DO $$ BEGIN
  UPDATE public.events SET approval_status = 'approved', payment_status = 'confirmed', reviewed_by = auth.uid()
   WHERE id = current_setting('qt.e')::uuid;
  IF NOT FOUND THEN RAISE EXCEPTION 'FAIL: adminas nepatvirtino'; END IF;
  PERFORM public.set_organizer_permission(current_setting('qt.o')::uuid, false);
END $$;
RESET ROLE;

-- 6. Atėmus: naujų nekuria, renginio neredaguoja, bet turnyrą užbaigia
INSERT INTO public.tournament_participants (tournament_id, user_id, status)
VALUES (current_setting('qt.t')::uuid, current_setting('qt.x')::uuid, 'confirmed');
SELECT pg_temp.login('qt.o');
SET LOCAL ROLE authenticated;
DO $$
DECLARE v jsonb;
BEGIN
  PERFORM pg_temp.expect_denied(format('INSERT INTO public.events (name, sport, owner_id) VALUES (''QT'', ''Tenisas'', %L)', auth.uid()), 'renginys atėmus teisę');
  PERFORM pg_temp.expect_denied(format('INSERT INTO public.tournaments (name, sport, owner_id, event_id) VALUES (''QT'', ''Tenisas'', %L, %L)', auth.uid(), current_setting('qt.e')), 'turnyras atėmus teisę');
  PERFORM pg_temp.expect_denied(format('UPDATE public.events SET name = ''X'' WHERE id = %L', current_setting('qt.e')), 'redagavimas atėmus teisę');
  UPDATE public.events SET status = 'in_progress' WHERE id = current_setting('qt.e')::uuid;
  INSERT INTO public.matches (tournament_id, stage, round, match_num, player1_id, player2_id, status)
  VALUES (current_setting('qt.t')::uuid, 'S1', 1, 1, current_setting('qt.x')::uuid, auth.uid(), 'pending');
  UPDATE public.matches SET status = 'completed', winner_id = auth.uid(), score_p1 = '0', score_p2 = '2'
  WHERE tournament_id = current_setting('qt.t')::uuid;
  v := public.finalize_tournament_results(current_setting('qt.t')::uuid,
    (SELECT jsonb_agg(jsonb_build_object('participant_id', id, 'final_place', 1))
     FROM public.tournament_participants WHERE tournament_id = current_setting('qt.t')::uuid));
  IF NOT (v ->> 'success')::boolean OR (v ->> 'pool')::int <> 20 THEN
    RAISE EXCEPTION 'FAIL: turnyro užbaigimas atėmus teisę: %', v; END IF;
END $$;
RESET ROLE;
DO $$ BEGIN RAISE EXCEPTION 'ALL_TESTS_PASSED'; END $$;
