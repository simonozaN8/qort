-- =============================================================================
-- QORT: Pranešimai apie turnyro pabaigą
--   Dalyviai gauna savo vietą, kai turnyras užbaigiamas. Organizatorius gauna
--   priminimą, kai etape nebeliko ką žaisti ir laukiama jo sprendimo.
-- =============================================================================

BEGIN;

-- -----------------------------------------------------------------------------
-- 1. Turnyras baigtas: vieta kiekvienam dalyviui ir jo komandos nariams
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_notify_tournament_finished()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  -- Divizionas rašomas tik tada, kai jų keli.
  v_divided boolean := (SELECT count(DISTINCT COALESCE(tp.division, 'Visi')) > 1
                        FROM public.tournament_participants tp WHERE tp.tournament_id = NEW.id);
BEGIN
  INSERT INTO public.user_notifications (user_id, type, title, body, payload)
  SELECT DISTINCT ON (x.user_id) x.user_id, 'tournament_finished',
         CASE WHEN x.final_place BETWEEN 1 AND 3
              THEN 'Sveikiname! ' || x.final_place || ' vieta'
              ELSE 'Turnyras baigtas' END,
         'Turnyras „' || COALESCE(NEW.name, 'Turnyras') || '“ baigtas. '
           || CASE
                WHEN x.final_place IS NULL THEN 'Mačų nesužaista, todėl vieta neskirta.'
                WHEN x.team_id IS NOT NULL THEN 'Jūsų komanda užėmė ' || x.final_place || ' vietą'
                ELSE 'Jūs užėmėte ' || x.final_place || ' vietą' END
           || CASE WHEN x.final_place IS NULL THEN ''
                   WHEN v_divided AND NULLIF(x.division, 'Visi') IS NOT NULL THEN ' (' || x.division || ').'
                   ELSE '.' END
           -- RP gauna tik registruotas dalyvis.
           || CASE WHEN x.own AND x.earned_rp > 0 THEN ' Gavote ' || x.earned_rp || ' RP.' ELSE '' END,
         jsonb_build_object('tournament_id', NEW.id, 'place', x.final_place)
  FROM (
    SELECT tp.user_id, true AS own, tp.final_place, tp.team_id, tp.division, tp.earned_rp
    FROM public.tournament_participants tp WHERE tp.tournament_id = NEW.id
    UNION ALL
    SELECT mem.user_id, false, tp.final_place, tp.team_id, tp.division, 0
    FROM public.tournament_participants tp
    JOIN public.teams tm ON tm.id = tp.team_id
    CROSS JOIN LATERAL (
      SELECT tm.creator_id AS user_id
      UNION
      SELECT tmem.user_id FROM public.team_members tmem
      JOIN public.team_invitations i ON i.team_id = tm.id AND i.invited_user_id = tmem.user_id
        AND i.invited_by = tm.creator_id AND i.status = 'accepted'
      WHERE tmem.team_id = tm.id
    ) mem
    WHERE tp.tournament_id = NEW.id
  ) x
  JOIN auth.users u ON u.id = x.user_id
  WHERE x.user_id IS DISTINCT FROM auth.uid()
  ORDER BY x.user_id, x.own DESC, x.final_place NULLS LAST;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS qort_notify_tournament_finished ON public.tournaments;
CREATE TRIGGER qort_notify_tournament_finished
  AFTER UPDATE ON public.tournaments
  FOR EACH ROW
  WHEN (NEW.finished_at IS NOT NULL AND OLD.finished_at IS NULL
        AND NEW.status IS DISTINCT FROM 'cancelled')
  EXECUTE FUNCTION public.qort_notify_tournament_finished();

-- -----------------------------------------------------------------------------
-- 2. Etape nebeliko ką žaisti: priminimas organizatoriui
--    Laukiama 3 minutes, nes kitas ratas ar mačas gali atsirasti pats.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.qort_notify_stage_done()
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$
  WITH played AS (
    -- Visi mačai: paprasti ir besikeičiančių porų grupės.
    SELECT m.tournament_id, m.stage,
           m.status IN ('completed', 'cancelled') AS done,
           m.status = 'completed' AS counted, m.updated_at AS at
    FROM public.matches m
    WHERE m.tournament_id IS NOT NULL
      AND m.player1_id IS NOT NULL AND m.player2_id IS NOT NULL
      AND COALESCE(m.match_details ->> 'score_str', '') <> 'BYE'
    UNION ALL
    SELECT r.tournament_id, r.stage, r.status IN ('completed', 'cancelled'),
           r.status = 'completed', r.completed_at
    FROM public.rotation_meetings r
  ), stages AS (
    SELECT p.tournament_id, p.stage, count(*) FILTER (WHERE p.counted) AS n, max(p.at) AS last,
           public.qort_match_stage(p.tournament_id, p.stage) AS cfg
    FROM played p
    WHERE NOT public.qort_tournament_is_closed(p.tournament_id)
    GROUP BY 1, 2
    HAVING bool_and(p.done) AND bool_or(p.counted)
  ), ready AS (
    SELECT s.*, t.name AS tournament, t.owner_id,
           s.cfg ->> 'format' LIKE '%Swiss%' AS swiss,
           ARRAY(SELECT x FROM unnest(ARRAY[s.cfg ->> 'advance_to', s.cfg ->> 'drop_to']) x
                 WHERE x IS NOT NULL AND x NOT IN ('', 'none')) AS next,
           EXISTS (SELECT 1 FROM played p WHERE p.tournament_id = s.tournament_id AND NOT p.done) AS others,
           (SELECT count(*) FROM played p WHERE p.tournament_id = s.tournament_id AND p.counted) AS total
    FROM stages s JOIN public.tournaments t ON t.id = s.tournament_id
    WHERE s.last < now() - interval '3 minutes' AND s.cfg IS NOT NULL
      -- Piramidėje kviečiama, kol nesibaigė jos laikas.
      AND (s.stage <> 'ladder' OR COALESCE(s.cfg ->> 'end_date', '') <> ''
           AND left(s.cfg ->> 'end_date', 10) < to_char(now() AT TIME ZONE 'Europe/Vilnius', 'YYYY-MM-DD'))
      AND (NOT public.qort_is_rotation_stage(s.cfg)
           OR (SELECT max(r.round) FROM public.rotation_meetings r
               WHERE r.tournament_id = s.tournament_id AND r.stage = s.stage)
              >= public.qort_rotation_setting(s.cfg, 'rounds'))
  ), notes AS (
    -- Dalyviai dar neperduoti į kitą etapą.
    SELECT r.tournament_id, r.owner_id, r.tournament,
           CASE WHEN r.swiss THEN 'Ratas sužaistas' ELSE 'Etapas sužaistas' END AS title,
           'Etapo „' || COALESCE(r.cfg ->> 'name', '') || '“ mačai baigti. '
             || CASE WHEN r.swiss THEN 'Valdymo pulte tęskite turnyrą.'
                     ELSE 'Valdymo pulte perduokite dalyvius toliau.' END AS body,
           concat_ws(':', r.tournament_id, r.stage, r.n) AS key
    FROM ready r
    WHERE cardinality(r.next) > 0
      AND NOT EXISTS (SELECT 1 FROM public.matches m
                      WHERE m.tournament_id = r.tournament_id AND m.stage = ANY (r.next))
      AND NOT EXISTS (SELECT 1 FROM public.rotation_meetings m
                      WHERE m.tournament_id = r.tournament_id AND m.stage = ANY (r.next))
    UNION
    -- Nebeliko nieko: galima užbaigti.
    SELECT r.tournament_id, r.owner_id, r.tournament, 'Visi mačai sužaisti',
           CASE WHEN bool_or(r.swiss) THEN 'Valdymo pulte sudarykite kitą ratą arba užbaikite turnyrą.'
                ELSE 'Valdymo pulte peržiūrėkite vietas ir užbaikite turnyrą.' END,
           concat_ws(':', r.tournament_id, 'finish', r.total)
    FROM ready r
    WHERE cardinality(r.next) = 0 AND NOT r.others
      -- Kitas etapas dar laukia perdavimo arba tebevyksta piramidė.
      AND NOT EXISTS (
        SELECT 1 FROM stages s WHERE s.tournament_id = r.tournament_id AND NOT EXISTS (
          SELECT 1 FROM ready q WHERE q.tournament_id = s.tournament_id AND q.stage = s.stage))
      AND NOT EXISTS (
        SELECT 1 FROM ready q WHERE q.tournament_id = r.tournament_id AND cardinality(q.next) > 0
          AND NOT EXISTS (SELECT 1 FROM played p
                          WHERE p.tournament_id = q.tournament_id AND p.stage = ANY (q.next)))
    GROUP BY r.tournament_id, r.owner_id, r.tournament, r.total
  )
  INSERT INTO public.user_notifications (user_id, type, title, body, payload)
  SELECT n.owner_id, 'tournament_progress', n.title,
         'Turnyras „' || COALESCE(n.tournament, 'Turnyras') || '“. ' || n.body,
         jsonb_build_object('tournament_id', n.tournament_id, 'key', n.key)
  FROM notes n JOIN auth.users u ON u.id = n.owner_id
  WHERE NOT EXISTS (SELECT 1 FROM public.user_notifications o
                    WHERE o.user_id = n.owner_id AND o.type = 'tournament_progress'
                      AND o.payload ->> 'key' = n.key);
$$;

SELECT cron.schedule('qort_stage_done', '*/5 * * * *', 'SELECT public.qort_notify_stage_done();');

REVOKE EXECUTE ON FUNCTION public.qort_notify_tournament_finished() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.qort_notify_stage_done() FROM PUBLIC, anon, authenticated;

COMMIT;
