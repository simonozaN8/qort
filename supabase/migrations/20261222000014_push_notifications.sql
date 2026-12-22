-- Pranešimai į telefoną: kiekvienas naujas user_notifications įrašas
-- perduodamas Edge funkcijai send-push, jei vartotojas įsijungė pranešimus.
BEGIN;

CREATE EXTENSION IF NOT EXISTS pg_net;

CREATE TABLE IF NOT EXISTS public.push_subscriptions (
  -- Siunčiama tik į žinomas naršyklių tarnybas (kitaip serveris kreiptųsi bet kur).
  endpoint text PRIMARY KEY CHECK (
    char_length(endpoint) < 2000 AND endpoint ~
    '^https://([a-z0-9-]+\.)*(fcm\.googleapis\.com|push\.services\.mozilla\.com|push\.apple\.com|notify\.windows\.com)/'),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  p256dh text NOT NULL CHECK (p256dh ~ '^[A-Za-z0-9_-]{87}$'),
  auth text NOT NULL CHECK (auth ~ '^[A-Za-z0-9_-]{22}$'),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS push_subscriptions_user ON public.push_subscriptions(user_id);
ALTER TABLE public.push_subscriptions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.push_subscriptions FROM PUBLIC, anon, authenticated;
GRANT SELECT, DELETE ON public.push_subscriptions TO service_role;

ALTER TABLE public.user_notifications ADD COLUMN IF NOT EXISTS pushed_at timestamptz;

-- Tame pačiame įrenginyje prisijungus kitam vartotojui, prenumerata pereina jam.
CREATE OR REPLACE FUNCTION public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Prisijunkite' USING ERRCODE = '42501';
  END IF;
  INSERT INTO public.push_subscriptions (endpoint, user_id, p256dh, auth)
  VALUES (p_endpoint, auth.uid(), p_p256dh, p_auth)
  ON CONFLICT (endpoint) DO UPDATE
    SET user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth;
  -- Vienam vartotojui paliekama 10 naujausių įrenginių.
  DELETE FROM public.push_subscriptions WHERE endpoint IN (
    SELECT endpoint FROM public.push_subscriptions
    WHERE user_id = auth.uid() ORDER BY created_at DESC OFFSET 10);
END;
$$;

CREATE OR REPLACE FUNCTION public.delete_push_subscription(p_endpoint text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path TO 'public'
AS $$
  DELETE FROM public.push_subscriptions WHERE endpoint = p_endpoint AND user_id = auth.uid();
$$;

REVOKE ALL ON FUNCTION public.save_push_subscription(text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.delete_push_subscription(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_push_subscription(text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.delete_push_subscription(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.qort_push_notification()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.push_subscriptions WHERE user_id = NEW.user_id) THEN
    PERFORM net.http_post(
      url := 'https://xrsewjtkxcudvxyxkpti.supabase.co/functions/v1/send-push',
      body := jsonb_build_object('id', NEW.id));
  END IF;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  -- Pranešimas programėlėje svarbesnis už išsiuntimą į telefoną.
  RAISE WARNING 'push %: %', NEW.id, SQLERRM;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.qort_push_notification() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS qort_push_notification ON public.user_notifications;
CREATE TRIGGER qort_push_notification AFTER INSERT ON public.user_notifications
FOR EACH ROW EXECUTE FUNCTION public.qort_push_notification();

COMMIT;
