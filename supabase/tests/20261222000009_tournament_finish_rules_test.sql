-- Testai migracijai 20261222000009_tournament_finish_rules.sql. NIEKO NEIŠSAUGO:
-- baigiasi klaida 'ALL_TESTS_PASSED'. Paleidimas:
--   supabase/tests/run_tournament_finish_rules_test.sh
CREATE TEMP TABLE qt (k text PRIMARY KEY, id uuid) ON COMMIT DROP;
GRANT ALL ON qt TO authenticated;
INSERT INTO qt
SELECT 'u' || row_number() OVER (ORDER BY p.id), p.id
FROM public.profiles p JOIN auth.users au ON au.id = p.id
WHERE NOT COALESCE(p.is_super_admin, false) AND NOT COALESCE(p.is_admin, false)
  AND lower(COALESCE(p.role, '')) NOT IN ('admin', 'superadmin')
ORDER BY p.id LIMIT 7;
INSERT INTO qt SELECT k, gen_random_uuid() FROM unnest(ARRAY['e','t','t2','t3']) k;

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

-- u1 — organizatorius be adminystės; u2..u6 — dalyviai, u7 — pašalinis.
INSERT INTO public.events (id, name, sport, owner_id, approval_status, payment_status, status)
VALUES (pg_temp.q('e'), 'QT', 'QT-sportas', pg_temp.q('u1'), 'approved', 'unpaid', 'open');
INSERT INTO public.tournaments (id, name, sport, owner_id, event_id, status)
SELECT pg_temp.q(k), 'QT ' || k, 'QT-sportas', pg_temp.q('u1'), pg_temp.q('e'), 'in_progress'
FROM unnest(ARRAY['t','t2','t3']) k;
INSERT INTO public.tournament_participants (tournament_id, user_id, status)
SELECT pg_temp.q('t'), pg_temp.q('u' || i), 'active' FROM generate_series(2, 6) i;
INSERT INTO public.tournament_participants (tournament_id, user_id, status)
SELECT pg_temp.q('t2'), pg_temp.q('u' || i), 'active' FROM generate_series(2, 3) i;

-- u2 nugalėjo u4; u3 laimėjo prieš neatvykusį u5 (W/O); finalas u2–u3 neįvyko;
-- u6 gavo tik BYE; dar vienas mačas be varžovų.
INSERT INTO public.matches (tournament_id, stage, round, match_num, player1_id, player2_id, status, winner_id, match_details)
VALUES
 (pg_temp.q('t'), 's', 1, 1, pg_temp.q('u2'), pg_temp.q('u4'), 'completed', pg_temp.q('u2'), '{}'),
 (pg_temp.q('t'), 's', 1, 2, pg_temp.q('u3'), pg_temp.q('u5'), 'completed', pg_temp.q('u3'), '{"walkover": true, "score_str": "W/O"}'),
 (pg_temp.q('t'), 's', 1, 3, pg_temp.q('u6'), NULL, 'completed', pg_temp.q('u6'), '{"score_str": "BYE"}'),
 (pg_temp.q('t'), 's', 2, 1, pg_temp.q('u2'), pg_temp.q('u3'), 'pending', NULL, '{}'),
 (pg_temp.q('t'), 's', 3, 1, NULL, NULL, 'pending', NULL, NULL);
-- Renginio datai praėjus lifecycle pats nustato 'finished' — užbaigti vis tiek galima.
UPDATE public.tournaments SET status = 'finished' WHERE id = pg_temp.q('t');

SELECT pg_temp.login('u7');
SET LOCAL ROLE authenticated;
SELECT pg_temp.expect_denied(format('SELECT public.finalize_tournament_results(%L, ''[]'')', pg_temp.q('t')), 'pašalinis užbaigia');
SELECT pg_temp.expect_denied(format('SELECT public.cancel_tournament(%L)', pg_temp.q('t2')), 'pašalinis atšaukia');
RESET ROLE;

SELECT pg_temp.login('u1');
SET LOCAL ROLE authenticated;
DO $$
DECLARE v jsonb; v_in jsonb;
BEGIN
  -- Klientas siunčia visus; nežaidusius serveris atmeta pats.
  SELECT jsonb_agg(jsonb_build_object('participant_id', tp.id, 'final_place',
      CASE WHEN tp.user_id IN (pg_temp.q('u2'), pg_temp.q('u3')) THEN 1
           WHEN tp.user_id = pg_temp.q('u4') THEN 5 ELSE 3 END, 'earned_xp', 25)) INTO v_in
  FROM public.tournament_participants tp WHERE tournament_id = pg_temp.q('t');
  v := public.finalize_tournament_results(pg_temp.q('t'), v_in);
  PERFORM pg_temp.ok((v->>'success')::boolean, 'užbaigimas: ' || v::text);
  PERFORM pg_temp.ok((v->>'awarded')::int = 3 AND (v->>'unplayed_matches')::int = 2, 'santrauka: ' || v::text);
  v := public.finalize_tournament_results(pg_temp.q('t'), v_in);
  PERFORM pg_temp.ok(v->>'error' = 'already_finished', 'antras užbaigimas');
  PERFORM pg_temp.ok(public.cancel_tournament(pg_temp.q('t'))->>'error' = 'already_finished', 'užbaigto atšaukimas');
  PERFORM pg_temp.expect_denied(format('UPDATE public.tournaments SET status = ''open'' WHERE id = %L', pg_temp.q('t')), 'užbaigto atidarymas');
  UPDATE public.tournaments SET finished_at = NULL WHERE id = pg_temp.q('t');
  PERFORM pg_temp.ok((SELECT finished_at IS NOT NULL FROM public.tournaments WHERE id = pg_temp.q('t')), 'finished_at nuvalytas');

  -- Niekas nežaidė: užbaigti nėra ko, bet atšaukti galima.
  v := public.finalize_tournament_results(pg_temp.q('t2'), '[]');
  PERFORM pg_temp.ok(v->>'error' = 'nothing_played', 'niekas nežaidė: ' || v::text);
  v := public.cancel_tournament(pg_temp.q('t2'), '  Nesusirinko dalyviai ');
  PERFORM pg_temp.ok((v->>'success')::boolean AND (v->>'notified')::int = 2, 'atšaukimas: ' || v::text);
  PERFORM pg_temp.ok(public.cancel_tournament(pg_temp.q('t2'))->>'error' = 'cancelled', 'antras atšaukimas');
  PERFORM pg_temp.expect_denied(format('UPDATE public.tournaments SET status = ''open'' WHERE id = %L', pg_temp.q('t2')), 'atšaukto atidarymas');
END $$;
RESET ROLE;

DO $$
DECLARE v_pool int := 30; v_tie int;
BEGIN
  -- Fondas pagal 3 žaidusius; 1–2 vieta dalijasi (25% + 15%) / 2.
  v_tie := round((public.qort_rp_for_place(1, v_pool) + public.qort_rp_for_place(2, v_pool)) / 2.0);
  PERFORM pg_temp.ok((SELECT count(*) = 2 FROM public.tournament_participants
    WHERE tournament_id = pg_temp.q('t') AND final_place = 1 AND earned_rp = v_tie
      AND user_id IN (pg_temp.q('u2'), pg_temp.q('u3'))), 'lygios 1–2 vietos');
  PERFORM pg_temp.ok((SELECT final_place = 3 AND earned_rp = public.qort_rp_for_place(3, v_pool)
    FROM public.tournament_participants WHERE tournament_id = pg_temp.q('t') AND user_id = pg_temp.q('u4')), '3 vieta be tarpų');
  PERFORM pg_temp.ok((SELECT count(*) = 2 FROM public.tournament_participants
    WHERE tournament_id = pg_temp.q('t') AND final_place IS NULL AND earned_rp = 0
      AND user_id IN (pg_temp.q('u5'), pg_temp.q('u6'))), 'nežaidę be vietos');
  PERFORM pg_temp.ok((SELECT count(*) = 3 AND sum(official_rp) = 2 * v_tie + public.qort_rp_for_place(3, v_pool)
    FROM public.user_sports WHERE sport = 'QT-sportas'), 'RP reitinge');
  PERFORM pg_temp.ok((SELECT count(*) = 2 FROM public.matches WHERE tournament_id = pg_temp.q('t')
    AND status = 'cancelled' AND match_details->>'outcome' = 'not_played'), 'neįvykę mačai');
  PERFORM pg_temp.ok((SELECT count(*) = 2 FROM public.user_notifications
    WHERE type = 'tournament_cancelled' AND body LIKE '%Priežastis: Nesusirinko dalyviai'), 'pranešimai');
  PERFORM pg_temp.ok((SELECT status = 'open' FROM public.events WHERE id = pg_temp.q('e')), 'renginys su kitais turnyrais lieka');
  UPDATE public.tournaments SET status = 'cancelled' WHERE id = pg_temp.q('t');
END $$;

-- Atšaukus paskutinį turnyrą atšaukiamas ir renginys.
SELECT pg_temp.login('u1');
SET LOCAL ROLE authenticated;
DO $$ BEGIN PERFORM public.cancel_tournament(pg_temp.q('t3')); END $$;
RESET ROLE;
DO $$ BEGIN
  PERFORM pg_temp.ok((SELECT status = 'cancelled' FROM public.events WHERE id = pg_temp.q('e')), 'renginys atšauktas');
  RAISE EXCEPTION 'ALL_TESTS_PASSED';
END $$;
