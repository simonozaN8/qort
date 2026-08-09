-- =============================================================================
-- Achievements + user_achievements + active_badges
-- =============================================================================

CREATE TABLE IF NOT EXISTS public.achievements (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  description TEXT NOT NULL,
  icon TEXT NOT NULL,
  category TEXT NOT NULL,
  tier TEXT DEFAULT 'bronze',
  criteria JSONB NOT NULL,
  reward_xp INTEGER DEFAULT 0,
  reward_bp INTEGER DEFAULT 0,
  is_hidden BOOLEAN DEFAULT FALSE,
  sort_order INTEGER DEFAULT 0
);

CREATE TABLE IF NOT EXISTS public.user_achievements (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  achievement_id TEXT NOT NULL REFERENCES public.achievements(id),
  unlocked_at TIMESTAMPTZ DEFAULT NOW(),
  progress_data JSONB DEFAULT '{}'::jsonb,
  UNIQUE (user_id, achievement_id)
);

CREATE INDEX IF NOT EXISTS idx_user_achievements_user
  ON public.user_achievements(user_id);

CREATE TABLE IF NOT EXISTS public.active_badges (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  badge_type TEXT NOT NULL,
  badge_data JSONB NOT NULL,
  earned_at TIMESTAMPTZ DEFAULT NOW(),
  expires_at TIMESTAMPTZ NOT NULL,
  is_active BOOLEAN DEFAULT TRUE
);

CREATE INDEX IF NOT EXISTS idx_active_badges_user_active
  ON public.active_badges(user_id, is_active, expires_at);

ALTER TABLE public.achievements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_achievements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.active_badges ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can view achievements catalog" ON public.achievements;
CREATE POLICY "Anyone can view achievements catalog"
  ON public.achievements FOR SELECT
  TO authenticated
  USING (true);

DROP POLICY IF EXISTS "Users can view own achievements" ON public.user_achievements;
CREATE POLICY "Users can view own achievements"
  ON public.user_achievements FOR SELECT
  TO authenticated
  USING (true);

DROP POLICY IF EXISTS "Users can view all badges" ON public.active_badges;
CREATE POLICY "Users can view all badges"
  ON public.active_badges FOR SELECT
  TO authenticated
  USING (true);

DROP POLICY IF EXISTS "Service role manages achievements" ON public.user_achievements;
CREATE POLICY "Service role manages achievements"
  ON public.user_achievements FOR INSERT
  TO service_role
  WITH CHECK (true);

DROP POLICY IF EXISTS "Service role manages badges" ON public.active_badges;
CREATE POLICY "Service role manages badges"
  ON public.active_badges FOR ALL
  TO service_role
  USING (true)
  WITH CHECK (true);
