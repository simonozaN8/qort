-- Asmeniniai organizatoriaus priminimai: apie mačą (susitarti, sužaisti,
-- patvirtinti rezultatą) ir apie nesumokėtą starto mokestį. Gavėjus ir tekstą
-- parenka serveris, tas pats priminimas kartojamas ne dažniau kaip kas 6 val.
BEGIN;

CREATE OR REPLACE FUNCTION public.send_tournament_reminders(
  p_tournament_id uuid,
  p_match_ids uuid[] DEFAULT '{}',
  p_participant_ids uuid[] DEFAULT '{}'
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_t record;
  v_total integer;
  v_notified integer;
BEGIN
  IF auth.uid() IS NULL
     OR NOT COALESCE(public.qort_caller_manages_tournament(p_tournament_id), false)
  THEN
    RAISE EXCEPTION 'Priminti gali tik turnyro organizatorius' USING ERRCODE = '42501';
  END IF;

  -- Užraktas, kad du paspaudimai vienu metu neišsiųstų to paties.
  SELECT id, COALESCE(NULLIF(btrim(name), ''), 'Turnyras') AS name, status, finished_at,
         COALESCE(NULLIF(btrim(venue_type), ''), 'Aikštelė') AS venue_type
  INTO v_t FROM public.tournaments WHERE id = p_tournament_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Turnyras nerastas';
  END IF;
  IF v_t.finished_at IS NOT NULL OR v_t.status = 'cancelled' THEN
    RAISE EXCEPTION 'Turnyras jau baigtas';
  END IF;

  WITH msg AS (
    SELECT u.user_id, 'match:' || m.id AS key, m.id AS match_id,
           CASE WHEN m.status = 'played_waiting'
                THEN 'Patvirtinkite rezultatą' ELSE 'Priminimas apie mačą' END AS title,
           'Turnyras „' || v_t.name || '“, varžovas ' ||
           COALESCE((SELECT NULLIF(btrim(o.team_name), '')
                     FROM public.tournament_participants o
                     WHERE o.tournament_id = m.tournament_id AND o.user_id = u.opponent_id
                     LIMIT 1), 'Žaidėjas') || '. ' ||
           CASE
             WHEN m.status = 'played_waiting' THEN
               'Varžovas įvedė rezultatą: patvirtinkite jį arba apskųskite.'
             WHEN m.scheduled_time IS NULL THEN
               'Mačas dar nesužaistas: susitarkite dėl laiko.'
             WHEN m.scheduled_time > now() THEN
               'Mačas ' || to_char(m.scheduled_time AT TIME ZONE 'Europe/Vilnius', 'MM-DD HH24:MI')
               || COALESCE(', ' || NULLIF(concat_ws(', ', NULLIF(btrim(m.location_name), ''),
                                                    v_t.venue_type || ' ' || NULLIF(btrim(m.venue_name), '')), ''), '') || '.'
             ELSE
               'Mačo laikas praėjo: įveskite rezultatą arba susitarkite dėl naujo laiko.'
           END AS body
    FROM public.matches m
    CROSS JOIN LATERAL (VALUES (m.player1_id, m.player2_id),
                               (m.player2_id, m.player1_id)) AS u(user_id, opponent_id)
    WHERE m.tournament_id = p_tournament_id
      AND m.id = ANY (p_match_ids)
      AND m.player1_id IS NOT NULL AND m.player2_id IS NOT NULL
      AND COALESCE(m.status, 'pending') NOT IN ('completed', 'cancelled', 'disputed')
      -- Rezultatą įvedusiam žaidėjui tvirtinti nereikia.
      AND (m.status IS DISTINCT FROM 'played_waiting'
           OR u.user_id::text IS DISTINCT FROM
              COALESCE(m.submitter_id::text, m.match_details ->> 'entered_by'))
    UNION ALL
    SELECT tp.user_id, 'payment', NULL, 'Nesumokėtas starto mokestis',
           'Turnyro „' || v_t.name || '“ starto mokestis dar nesumokėtas. '
           || 'Jei jau sumokėjote, praneškite organizatoriui.'
    FROM public.tournament_participants tp
    WHERE tp.tournament_id = p_tournament_id
      AND tp.id = ANY (p_participant_ids)
      AND tp.payment_status IN ('unpaid', 'pending', 'needs_payment')
  ), target AS (
    SELECT DISTINCT ON (msg.user_id, msg.key) msg.*
    FROM msg JOIN auth.users au ON au.id = msg.user_id
  ), ins AS (
    INSERT INTO public.user_notifications (user_id, type, title, body, payload)
    SELECT t.user_id, 'tournament_reminder', t.title, t.body,
           jsonb_strip_nulls(jsonb_build_object(
             'tournament_id', p_tournament_id, 'match_id', t.match_id, 'key', t.key))
    FROM target t
    WHERE NOT EXISTS (
      SELECT 1 FROM public.user_notifications n
      WHERE n.user_id = t.user_id
        AND n.type = 'tournament_reminder'
        AND n.payload ->> 'tournament_id' = p_tournament_id::text
        AND n.payload ->> 'key' = t.key
        AND n.title = t.title
        AND n.created_at > now() - interval '6 hours')
    RETURNING 1
  )
  SELECT (SELECT count(*) FROM target), (SELECT count(*) FROM ins)
  INTO v_total, v_notified;

  RETURN jsonb_build_object('notified', v_notified, 'skipped', v_total - v_notified);
END;
$$;

REVOKE ALL ON FUNCTION public.send_tournament_reminders(uuid, uuid[], uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.send_tournament_reminders(uuid, uuid[], uuid[]) TO authenticated;

COMMIT;
