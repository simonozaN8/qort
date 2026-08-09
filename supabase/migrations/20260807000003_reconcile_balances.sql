-- =============================================================================
-- XP < 1000 fix + ledger ↔ profiles sinchronizacija
-- =============================================================================

-- 1) Visiems su xp < 1000 pakelti iki 1000 (welcome minimumas)
UPDATE public.profiles
SET
  xp = 1000,
  total_xp = GREATEST(COALESCE(total_xp, 0), 1000)
WHERE COALESCE(xp, 0) < 1000;

-- 2) XP reconciliation — jei DB != ledger sum, įrašom adjustment
DO $$
DECLARE
  p RECORD;
  ledger_sum INTEGER;
  db_balance INTEGER;
  diff INTEGER;
BEGIN
  FOR p IN SELECT id, COALESCE(xp, 0) AS xp FROM public.profiles LOOP
    SELECT COALESCE(SUM(amount), 0) INTO ledger_sum
    FROM public.points_ledger
    WHERE user_id = p.id AND point_type = 'xp';

    db_balance := p.xp;
    diff := db_balance - ledger_sum;

    IF diff <> 0 THEN
      INSERT INTO public.points_ledger (
        user_id, point_type, amount, balance_after, action_code, label, metadata, created_at
      ) VALUES (
        p.id,
        'xp',
        diff,
        db_balance,
        'balance_reconciliation',
        CASE WHEN diff > 0 THEN 'Balanso sinchronizacija' ELSE 'Balanso korekcija' END,
        jsonb_build_object(
          'source', 'migration',
          'db_balance', db_balance,
          'ledger_sum', ledger_sum
        ),
        NOW()
      );
    END IF;
  END LOOP;
END $$;

-- 3) BP reconciliation (Simonoza 2525 vs ~300 mačų)
DO $$
DECLARE
  p RECORD;
  ledger_sum INTEGER;
  db_balance INTEGER;
  diff INTEGER;
BEGIN
  FOR p IN
    SELECT id, COALESCE(blitz_points, 0) AS blitz_points
    FROM public.profiles
  LOOP
    SELECT COALESCE(SUM(amount), 0) INTO ledger_sum
    FROM public.points_ledger
    WHERE user_id = p.id AND point_type = 'bp';

    db_balance := p.blitz_points;
    diff := db_balance - ledger_sum;

    IF diff <> 0 THEN
      INSERT INTO public.points_ledger (
        user_id, point_type, amount, balance_after, action_code, label, metadata, created_at
      ) VALUES (
        p.id,
        'bp',
        diff,
        db_balance,
        'balance_reconciliation',
        CASE WHEN diff > 0 THEN 'Balanso sinchronizacija' ELSE 'Balanso korekcija' END,
        jsonb_build_object(
          'source', 'migration',
          'db_balance', db_balance,
          'ledger_sum', ledger_sum
        ),
        NOW()
      );
    END IF;
  END LOOP;
END $$;

-- 4) Atnaujinti balance_after chronologiškai (XP)
DO $$
DECLARE
  r RECORD;
  running INTEGER;
  uid UUID;
BEGIN
  FOR uid IN SELECT DISTINCT user_id FROM public.points_ledger WHERE point_type = 'xp' LOOP
    running := 0;
    FOR r IN
      SELECT id, amount
      FROM public.points_ledger
      WHERE user_id = uid AND point_type = 'xp'
      ORDER BY created_at ASC, id ASC
    LOOP
      running := running + r.amount;
      UPDATE public.points_ledger SET balance_after = running WHERE id = r.id;
    END LOOP;
  END LOOP;
END $$;

-- 5) Atnaujinti balance_after chronologiškai (BP)
DO $$
DECLARE
  r RECORD;
  running INTEGER;
  uid UUID;
BEGIN
  FOR uid IN SELECT DISTINCT user_id FROM public.points_ledger WHERE point_type = 'bp' LOOP
    running := 0;
    FOR r IN
      SELECT id, amount
      FROM public.points_ledger
      WHERE user_id = uid AND point_type = 'bp'
      ORDER BY created_at ASC, id ASC
    LOOP
      running := running + r.amount;
      UPDATE public.points_ledger SET balance_after = running WHERE id = r.id;
    END LOOP;
  END LOOP;
END $$;
