-- =============================================================================
-- Golden fixture export + patikra po finish
-- Paleisti Supabase SQL Editor (service role / postgres).
--
-- 1) Abu WITH params blokai — įrašykite TĄ PATĮ UUID.
-- 2) Paleiskite visą skriptą (SQL Editor gali parodyti 2 result set'us).
-- 3) Pirmas rezultatas — JSON (Copy → fixtures/golden/G7-se-8-rp500.json).
-- 4) Antras rezultatas — PASS/FAIL eilutės.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1) JSON export
-- -----------------------------------------------------------------------------
WITH params AS (
  SELECT '00000000-0000-0000-0000-000000000000'::uuid AS tournament_id
),
t AS (
  SELECT to_jsonb(tournaments.*) AS row
  FROM public.tournaments, params
  WHERE tournaments.id = params.tournament_id
),
m AS (
  SELECT COALESCE(jsonb_agg(to_jsonb(matches.*) ORDER BY round, match_num, created_at), '[]'::jsonb) AS rows
  FROM public.matches, params
  WHERE matches.tournament_id = params.tournament_id
),
p AS (
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id', tp.id,
        'user_id', tp.user_id,
        'team_name', tp.team_name,
        'division', tp.division,
        'final_place', tp.final_place,
        'earned_xp', tp.earned_xp,
        'earned_rp', tp.earned_rp,
        'status', tp.status
      )
      ORDER BY tp.final_place NULLS LAST, tp.team_name
    ),
    '[]'::jsonb
  ) AS rows
  FROM public.tournament_participants tp, params
  WHERE tp.tournament_id = params.tournament_id
)
SELECT jsonb_pretty(
  jsonb_build_object(
    'exported_at', NOW(),
    'tournament_id', (SELECT tournament_id FROM params),
    'tournament', (SELECT row FROM t),
    'matches', (SELECT rows FROM m),
    'tournament_participants', (SELECT rows FROM p)
  )
) AS golden_fixture;

-- -----------------------------------------------------------------------------
-- 2) Patikra (G7: SE-8, rp_value=500, be round 99)
--    RP juostos (NE viso pool suma):
--      1 vieta = 125 (25%), 2 = 75 (15%), 3–4 = 40 (8%), 5–8 = 20 (4%)
--    SE-8 be placement mačų (highest_round fallback) paprastai:
--      vietos 1, 2, 5, 5, 8, 8, 8, 8  — NE unikalios 1–8
-- -----------------------------------------------------------------------------
WITH params AS (
  SELECT '00000000-0000-0000-0000-000000000000'::uuid AS tournament_id
),
t AS (
  SELECT *
  FROM public.tournaments, params
  WHERE tournaments.id = params.tournament_id
),
parts AS (
  SELECT tp.*
  FROM public.tournament_participants tp, params
  WHERE tp.tournament_id = params.tournament_id
),
ms AS (
  SELECT matches.*
  FROM public.matches, params
  WHERE matches.tournament_id = params.tournament_id
),
expected_rp AS (
  SELECT
    p.user_id,
    p.final_place,
    p.earned_rp,
    GREATEST(
      1,
      ROUND(
        COALESCE(NULLIF(t.rp_value, 0), (SELECT COUNT(*) FROM parts) * 10)
        * CASE
            WHEN p.final_place = 1 THEN 0.25
            WHEN p.final_place = 2 THEN 0.15
            WHEN p.final_place <= 4 THEN 0.08
            WHEN p.final_place <= 8 THEN 0.04
            WHEN p.final_place <= 16 THEN 0.02
            WHEN p.final_place <= 32 THEN 0.01
            WHEN p.final_place <= 64 THEN 0.005
            WHEN p.final_place <= 128 THEN 0.0025
            ELSE 0.001
          END
      )::int
    ) AS expected_rp
  FROM parts p
  CROSS JOIN t
)
SELECT check_name, ok, detail
FROM (
  SELECT 1 AS ord, 'tournament_found'::text AS check_name,
         EXISTS (SELECT 1 FROM t) AS ok,
         COALESCE((SELECT name FROM t), 'NOT FOUND') AS detail
  UNION ALL
  SELECT 2, 'status_finished',
         (SELECT status FROM t) IN ('finished', 'completed'),
         COALESCE((SELECT status FROM t), 'null')
  UNION ALL
  SELECT 3, 'rp_value_is_500',
         (SELECT rp_value FROM t) = 500,
         COALESCE((SELECT rp_value::text FROM t), 'null')
  UNION ALL
  SELECT 4, 'participant_count_8',
         (SELECT COUNT(*) FROM parts) = 8,
         (SELECT COUNT(*)::text FROM parts)
  UNION ALL
  SELECT 5, 'all_have_final_place',
         (SELECT COUNT(*) FROM parts WHERE final_place IS NULL OR final_place <= 0) = 0,
         format('%s / %s turi final_place',
           (SELECT COUNT(*) FROM parts WHERE final_place > 0),
           (SELECT COUNT(*) FROM parts))
  UNION ALL
  SELECT 6, 'places_in_1_to_8',
         (SELECT COUNT(*) FROM parts WHERE final_place BETWEEN 1 AND 8) = 8,
         (SELECT string_agg(final_place::text, ',' ORDER BY final_place) FROM parts)
  UNION ALL
  SELECT 7, 'has_place_1_and_2',
         (SELECT COUNT(*) FROM parts WHERE final_place = 1) = 1
         AND (SELECT COUNT(*) FROM parts WHERE final_place = 2) = 1,
         format('1-vietų: %s, 2-vietų: %s',
           (SELECT COUNT(*) FROM parts WHERE final_place = 1),
           (SELECT COUNT(*) FROM parts WHERE final_place = 2))
  UNION ALL
  SELECT 8, 'no_round_99_98_97',
         (SELECT COUNT(*) FROM ms WHERE round IN (99, 98, 97)) = 0,
         format('placement mačų: %s', (SELECT COUNT(*) FROM ms WHERE round IN (99, 98, 97)))
  UNION ALL
  SELECT 9, 'all_playable_matches_completed',
         NOT EXISTS (
           SELECT 1 FROM ms
           WHERE player1_id IS NOT NULL
             AND player2_id IS NOT NULL
             AND COALESCE(match_details->>'score_str', '') <> 'BYE'
             AND status NOT IN ('completed', 'cancelled')
         ),
         format('nebaigtų tikrų mačų: %s',
           (SELECT COUNT(*) FROM ms
            WHERE player1_id IS NOT NULL AND player2_id IS NOT NULL
              AND COALESCE(match_details->>'score_str', '') <> 'BYE'
              AND status NOT IN ('completed', 'cancelled')))
  UNION ALL
  SELECT 10, 'all_have_earned_rp',
         (SELECT COUNT(*) FROM parts WHERE COALESCE(earned_rp, 0) <= 0) = 0,
         format('earned_rp suma = %s (NE lygu pool 500 — juostos, ne 100%% dalinimas)',
           (SELECT COALESCE(SUM(earned_rp), 0) FROM parts))
  UNION ALL
  SELECT 11, 'earned_rp_matches_bands',
         NOT EXISTS (SELECT 1 FROM expected_rp WHERE earned_rp IS DISTINCT FROM expected_rp),
         (SELECT string_agg(
            format('%s vieta → %s RP (tikėtasi %s)', final_place, earned_rp, expected_rp),
            ' | ' ORDER BY final_place
          ) FROM expected_rp)
  UNION ALL
  SELECT 12, 'place_1_rp_is_125',
         (SELECT earned_rp FROM parts WHERE final_place = 1 LIMIT 1) = 125,
         COALESCE((SELECT earned_rp::text FROM parts WHERE final_place = 1 LIMIT 1), 'nėra 1 vietos')
  UNION ALL
  SELECT 13, 'all_have_earned_xp',
         (SELECT COUNT(*) FROM parts WHERE earned_xp IS NULL) = 0,
         format('earned_xp: %s',
           (SELECT string_agg(earned_xp::text, ',' ORDER BY final_place) FROM parts))
) checks
ORDER BY ord;
