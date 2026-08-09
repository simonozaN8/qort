-- =============================================================================
-- Užpildyti points_ledger istoriniais duomenimis (idempotentiška)
-- Tik user_id, kurie egzistuoja profiles (be orphan FK klaidų)
-- =============================================================================

-- 1. Welcome +1000 XP visiems (iš profiles — OK)
INSERT INTO public.points_ledger (
  user_id, point_type, amount, action_code, label, metadata, created_at
)
SELECT
  p.id,
  'xp',
  1000,
  'welcome_bonus',
  'Sveikas atvykęs!',
  '{"source": "migration"}'::jsonb,
  p.created_at
FROM public.profiles p
WHERE NOT EXISTS (
  SELECT 1 FROM public.points_ledger pl
  WHERE pl.user_id = p.id
    AND pl.action_code = 'welcome_bonus'
    AND pl.point_type = 'xp'
);

-- 2. Blitz lobby sukūrimai +15 XP (tik jei host yra profiles)
INSERT INTO public.points_ledger (
  user_id, point_type, amount, action_code, label,
  reference_id, reference_type, created_at
)
SELECT
  bl.host_id,
  'xp',
  15,
  'blitz_lobby_created',
  'Sukurta lobby: ' || COALESCE(bl.name, bl.sport, 'Blitz'),
  bl.id,
  'blitz_lobby',
  bl.created_at
FROM public.blitz_lobbies bl
INNER JOIN public.profiles p ON p.id = bl.host_id
WHERE bl.host_id IS NOT NULL
  AND NOT EXISTS (
    SELECT 1 FROM public.points_ledger pl
    WHERE pl.reference_id = bl.id
      AND pl.reference_type = 'blitz_lobby'
      AND pl.action_code = 'blitz_lobby_created'
  );

-- 3. Blitz lobby prisijungimai +10 XP (ne host'ams, tik su profiliu)
INSERT INTO public.points_ledger (
  user_id, point_type, amount, action_code, label,
  reference_id, reference_type, created_at
)
SELECT
  bp.user_id,
  'xp',
  10,
  'blitz_lobby_joined',
  'Prisijungei prie: ' || COALESCE(bl.name, bl.sport, 'Blitz'),
  bp.lobby_id,
  'blitz_participant',
  COALESCE(bp.created_at, bl.created_at, NOW())
FROM public.blitz_participants bp
INNER JOIN public.blitz_lobbies bl ON bl.id = bp.lobby_id
INNER JOIN public.profiles p ON p.id = bp.user_id
WHERE bl.host_id IS DISTINCT FROM bp.user_id
  AND NOT EXISTS (
    SELECT 1 FROM public.points_ledger pl
    WHERE pl.reference_id = bp.lobby_id
      AND pl.reference_type = 'blitz_participant'
      AND pl.user_id = bp.user_id
      AND pl.action_code = 'blitz_lobby_joined'
  );

-- 4. Turnyrų registracijos +25 XP
INSERT INTO public.points_ledger (
  user_id, point_type, amount, action_code, label,
  reference_id, reference_type, created_at
)
SELECT
  tp.user_id,
  'xp',
  25,
  'tournament_registered',
  'Užregistruotas: ' || COALESCE(t.name, 'Turnyras'),
  tp.tournament_id,
  'tournament_participant',
  COALESCE(tp.created_at, NOW())
FROM public.tournament_participants tp
INNER JOIN public.tournaments t ON t.id = tp.tournament_id
INNER JOIN public.profiles p ON p.id = tp.user_id
WHERE NOT EXISTS (
  SELECT 1 FROM public.points_ledger pl
  WHERE pl.reference_id = tp.tournament_id
    AND pl.reference_type = 'tournament_participant'
    AND pl.user_id = tp.user_id
    AND pl.action_code = 'tournament_registered'
);

-- 5a. XP už mačus — Player 1
INSERT INTO public.points_ledger (
  user_id, point_type, amount, action_code, label,
  reference_id, reference_type, metadata, created_at
)
SELECT
  m.player1_id,
  'xp',
  CASE WHEN m.winner_id = m.player1_id THEN 25 ELSE 10 END,
  CASE
    WHEN (m.match_details->>'match_type') = 'blitz' THEN
      (CASE WHEN m.winner_id = m.player1_id THEN 'blitz_match_won' ELSE 'blitz_match_lost' END)
    ELSE
      (CASE WHEN m.winner_id = m.player1_id THEN 'match_won' ELSE 'match_lost' END)
  END,
  CASE WHEN m.winner_id = m.player1_id THEN 'Laimėjai mačą' ELSE 'Pralaimėjai mačą' END,
  m.id,
  'match',
  jsonb_build_object('match_type', COALESCE(m.match_details->>'match_type', 'training')),
  COALESCE(m.completed_at, m.created_at, NOW())
FROM public.matches m
INNER JOIN public.profiles p ON p.id = m.player1_id
WHERE m.status = 'completed'
  AND m.player1_id IS NOT NULL
  AND m.winner_id IS NOT NULL
  AND NOT EXISTS (
    SELECT 1 FROM public.points_ledger pl
    WHERE pl.reference_id = m.id
      AND pl.reference_type = 'match'
      AND pl.point_type = 'xp'
      AND pl.user_id = m.player1_id
  );

-- 5b. XP už mačus — Player 2
INSERT INTO public.points_ledger (
  user_id, point_type, amount, action_code, label,
  reference_id, reference_type, metadata, created_at
)
SELECT
  m.player2_id,
  'xp',
  CASE WHEN m.winner_id = m.player2_id THEN 25 ELSE 10 END,
  CASE
    WHEN (m.match_details->>'match_type') = 'blitz' THEN
      (CASE WHEN m.winner_id = m.player2_id THEN 'blitz_match_won' ELSE 'blitz_match_lost' END)
    ELSE
      (CASE WHEN m.winner_id = m.player2_id THEN 'match_won' ELSE 'match_lost' END)
  END,
  CASE WHEN m.winner_id = m.player2_id THEN 'Laimėjai mačą' ELSE 'Pralaimėjai mačą' END,
  m.id,
  'match',
  jsonb_build_object('match_type', COALESCE(m.match_details->>'match_type', 'training')),
  COALESCE(m.completed_at, m.created_at, NOW())
FROM public.matches m
INNER JOIN public.profiles p ON p.id = m.player2_id
WHERE m.status = 'completed'
  AND m.player2_id IS NOT NULL
  AND m.winner_id IS NOT NULL
  AND NOT EXISTS (
    SELECT 1 FROM public.points_ledger pl
    WHERE pl.reference_id = m.id
      AND pl.reference_type = 'match'
      AND pl.point_type = 'xp'
      AND pl.user_id = m.player2_id
  );

-- 6a. BP už Blitz — Player 1
INSERT INTO public.points_ledger (
  user_id, point_type, amount, action_code, label,
  reference_id, reference_type, created_at
)
SELECT
  m.player1_id,
  'bp',
  CASE WHEN m.winner_id = m.player1_id THEN 50 ELSE 10 END,
  CASE WHEN m.winner_id = m.player1_id THEN 'blitz_bp_won' ELSE 'blitz_bp_lost' END,
  CASE WHEN m.winner_id = m.player1_id THEN 'Blitz laimėjimas' ELSE 'Blitz pralaimėjimas' END,
  m.id,
  'match',
  COALESCE(m.completed_at, m.created_at, NOW())
FROM public.matches m
INNER JOIN public.profiles p ON p.id = m.player1_id
WHERE m.status = 'completed'
  AND (m.match_details->>'match_type') = 'blitz'
  AND m.player1_id IS NOT NULL
  AND m.winner_id IS NOT NULL
  AND NOT EXISTS (
    SELECT 1 FROM public.points_ledger pl
    WHERE pl.reference_id = m.id
      AND pl.reference_type = 'match'
      AND pl.point_type = 'bp'
      AND pl.user_id = m.player1_id
  );

-- 6b. BP — Player 2
INSERT INTO public.points_ledger (
  user_id, point_type, amount, action_code, label,
  reference_id, reference_type, created_at
)
SELECT
  m.player2_id,
  'bp',
  CASE WHEN m.winner_id = m.player2_id THEN 50 ELSE 10 END,
  CASE WHEN m.winner_id = m.player2_id THEN 'blitz_bp_won' ELSE 'blitz_bp_lost' END,
  CASE WHEN m.winner_id = m.player2_id THEN 'Blitz laimėjimas' ELSE 'Blitz pralaimėjimas' END,
  m.id,
  'match',
  COALESCE(m.completed_at, m.created_at, NOW())
FROM public.matches m
INNER JOIN public.profiles p ON p.id = m.player2_id
WHERE m.status = 'completed'
  AND (m.match_details->>'match_type') = 'blitz'
  AND m.player2_id IS NOT NULL
  AND m.winner_id IS NOT NULL
  AND NOT EXISTS (
    SELECT 1 FROM public.points_ledger pl
    WHERE pl.reference_id = m.id
      AND pl.reference_type = 'match'
      AND pl.point_type = 'bp'
      AND pl.user_id = m.player2_id
  );

-- 7. Team Blitz mačai (winner_team_id) — tik žaidėjai su esamu profiliu
DO $$
DECLARE
  m RECORD;
  details JSONB;
  is_blitz BOOLEAN;
  is_bye BOOLEAN;
  winner_team_id TEXT;
  t1_id TEXT;
  t2_id TEXT;
  t1_players UUID[];
  t2_players UUID[];
  uid UUID;
  won BOOLEAN;
  xp_amt INTEGER;
  bp_amt INTEGER;
  xp_code TEXT;
  bp_code TEXT;
  completed TIMESTAMPTZ;
BEGIN
  FOR m IN
    SELECT *
    FROM public.matches
    WHERE status = 'completed'
      AND match_details ? 'team1_id'
      AND match_details ? 'winner_team_id'
  LOOP
    details := COALESCE(m.match_details, '{}'::jsonb);
    is_blitz := (details->>'match_type') = 'blitz';
    is_bye := COALESCE((details->>'is_bye')::boolean, false)
              OR (details->>'is_bye') = 'true';
    IF is_bye THEN
      CONTINUE;
    END IF;

    completed := COALESCE(m.completed_at, m.created_at, NOW());
    winner_team_id := details->>'winner_team_id';
    t1_id := details->>'team1_id';
    t2_id := details->>'team2_id';
    IF winner_team_id IS NULL OR t1_id IS NULL THEN
      CONTINUE;
    END IF;

    SELECT ARRAY(
      SELECT jsonb_array_elements_text(COALESCE(details->'team1_players', '[]'::jsonb))::uuid
    ) INTO t1_players;
    SELECT ARRAY(
      SELECT jsonb_array_elements_text(COALESCE(details->'team2_players', '[]'::jsonb))::uuid
    ) INTO t2_players;

    FOREACH uid IN ARRAY COALESCE(t1_players, ARRAY[]::uuid[]) LOOP
      -- Skip orphan / deleted profiles
      IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = uid) THEN
        CONTINUE;
      END IF;

      won := (winner_team_id = t1_id);
      xp_amt := CASE WHEN won THEN 25 ELSE 10 END;
      bp_amt := CASE WHEN won THEN 50 ELSE 10 END;
      xp_code := CASE
        WHEN is_blitz AND won THEN 'blitz_match_won'
        WHEN is_blitz THEN 'blitz_match_lost'
        WHEN won THEN 'match_won'
        ELSE 'match_lost'
      END;
      bp_code := CASE WHEN won THEN 'blitz_bp_won' ELSE 'blitz_bp_lost' END;

      IF NOT EXISTS (
        SELECT 1 FROM public.points_ledger
        WHERE reference_id = m.id AND reference_type = 'match'
          AND point_type = 'xp' AND user_id = uid
      ) THEN
        INSERT INTO public.points_ledger (
          user_id, point_type, amount, action_code, label,
          reference_id, reference_type, metadata, created_at
        ) VALUES (
          uid, 'xp', xp_amt, xp_code,
          CASE WHEN won THEN 'Laimėjai mačą' ELSE 'Pralaimėjai mačą' END,
          m.id, 'match',
          jsonb_build_object('match_type', COALESCE(details->>'match_type', 'training'), 'team', true),
          completed
        );
      END IF;

      IF is_blitz AND NOT EXISTS (
        SELECT 1 FROM public.points_ledger
        WHERE reference_id = m.id AND reference_type = 'match'
          AND point_type = 'bp' AND user_id = uid
      ) THEN
        INSERT INTO public.points_ledger (
          user_id, point_type, amount, action_code, label,
          reference_id, reference_type, metadata, created_at
        ) VALUES (
          uid, 'bp', bp_amt, bp_code,
          CASE WHEN won THEN 'Blitz laimėjimas' ELSE 'Blitz pralaimėjimas' END,
          m.id, 'match',
          jsonb_build_object('match_type', 'blitz', 'team', true),
          completed
        );
      END IF;
    END LOOP;

    FOREACH uid IN ARRAY COALESCE(t2_players, ARRAY[]::uuid[]) LOOP
      IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = uid) THEN
        CONTINUE;
      END IF;

      won := (winner_team_id = t2_id);
      xp_amt := CASE WHEN won THEN 25 ELSE 10 END;
      bp_amt := CASE WHEN won THEN 50 ELSE 10 END;
      xp_code := CASE
        WHEN is_blitz AND won THEN 'blitz_match_won'
        WHEN is_blitz THEN 'blitz_match_lost'
        WHEN won THEN 'match_won'
        ELSE 'match_lost'
      END;
      bp_code := CASE WHEN won THEN 'blitz_bp_won' ELSE 'blitz_bp_lost' END;

      IF NOT EXISTS (
        SELECT 1 FROM public.points_ledger
        WHERE reference_id = m.id AND reference_type = 'match'
          AND point_type = 'xp' AND user_id = uid
      ) THEN
        INSERT INTO public.points_ledger (
          user_id, point_type, amount, action_code, label,
          reference_id, reference_type, metadata, created_at
        ) VALUES (
          uid, 'xp', xp_amt, xp_code,
          CASE WHEN won THEN 'Laimėjai mačą' ELSE 'Pralaimėjai mačą' END,
          m.id, 'match',
          jsonb_build_object('match_type', COALESCE(details->>'match_type', 'training'), 'team', true),
          completed
        );
      END IF;

      IF is_blitz AND NOT EXISTS (
        SELECT 1 FROM public.points_ledger
        WHERE reference_id = m.id AND reference_type = 'match'
          AND point_type = 'bp' AND user_id = uid
      ) THEN
        INSERT INTO public.points_ledger (
          user_id, point_type, amount, action_code, label,
          reference_id, reference_type, metadata, created_at
        ) VALUES (
          uid, 'bp', bp_amt, bp_code,
          CASE WHEN won THEN 'Blitz laimėjimas' ELSE 'Blitz pralaimėjimas' END,
          m.id, 'match',
          jsonb_build_object('match_type', 'blitz', 'team', true),
          completed
        );
      END IF;
    END LOOP;
  END LOOP;
END $$;
