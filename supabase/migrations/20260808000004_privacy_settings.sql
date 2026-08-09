-- =============================================================================
-- User privacy settings
-- =============================================================================

CREATE TABLE IF NOT EXISTS public.user_privacy_settings (
  user_id UUID PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  profile_visibility TEXT DEFAULT 'public'
    CHECK (profile_visibility IN ('public', 'friends', 'private')),
  show_stats BOOLEAN DEFAULT TRUE,
  show_rp_chart BOOLEAN DEFAULT TRUE,
  show_phone BOOLEAN DEFAULT FALSE,
  show_email BOOLEAN DEFAULT FALSE,
  show_sport_levels BOOLEAN DEFAULT TRUE,
  allow_others_add_me BOOLEAN DEFAULT TRUE,
  updated_at TIMESTAMPTZ DEFAULT NOW()
);

ALTER TABLE public.user_privacy_settings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own privacy" ON public.user_privacy_settings;
CREATE POLICY "Users can view own privacy"
  ON public.user_privacy_settings FOR SELECT
  USING (auth.uid() = user_id);

DROP POLICY IF EXISTS "Users can update own privacy" ON public.user_privacy_settings;
CREATE POLICY "Users can update own privacy"
  ON public.user_privacy_settings FOR ALL
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

INSERT INTO public.user_privacy_settings (user_id)
SELECT id FROM public.profiles
ON CONFLICT (user_id) DO NOTHING;

CREATE OR REPLACE FUNCTION public.create_privacy_defaults()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.user_privacy_settings (user_id)
  VALUES (NEW.id)
  ON CONFLICT (user_id) DO NOTHING;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trigger_create_privacy ON public.profiles;
CREATE TRIGGER trigger_create_privacy
  AFTER INSERT ON public.profiles
  FOR EACH ROW
  EXECUTE FUNCTION public.create_privacy_defaults();
