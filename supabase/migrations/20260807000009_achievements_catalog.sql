-- =============================================================================
-- Achievements katalogas
-- =============================================================================

INSERT INTO public.achievements (
  id, name, description, icon, category, tier, criteria, reward_xp, sort_order
) VALUES
  ('first_login', 'Sveiki atvykę!', 'Prisijunk pirmą kartą', 'sparkles', 'onboarding', 'bronze',
    '{"type": "welcome"}'::jsonb, 50, 1),
  ('profile_complete', 'Pilnas profilis', 'Užpildyk avatarą, miestą ir sportus', 'user-check', 'onboarding', 'bronze',
    '{"type": "profile_complete"}'::jsonb, 25, 2),

  ('first_match', 'Pirmas mačas', 'Sužaisk pirmą mačą', 'play', 'milestones', 'bronze',
    '{"type": "match_count", "count": 1}'::jsonb, 25, 10),
  ('first_win', 'Pirma pergalė', 'Laimėk pirmą mačą', 'trophy', 'milestones', 'bronze',
    '{"type": "wins_count", "count": 1}'::jsonb, 50, 11),
  ('first_tournament', 'Pirmas turnyras', 'Užsiregistruok į turnyrą', 'medal', 'milestones', 'bronze',
    '{"type": "tournament_count", "count": 1}'::jsonb, 50, 12),
  ('first_blitz', 'Pirmas Blitz', 'Dalyvauk Blitz lobby', 'zap', 'milestones', 'bronze',
    '{"type": "blitz_count", "count": 1}'::jsonb, 30, 13),

  ('matches_10', '10 mačų', 'Sužaisk 10 mačų', 'flame', 'volume', 'bronze',
    '{"type": "match_count", "count": 10}'::jsonb, 100, 20),
  ('matches_50', '50 mačų', 'Sužaisk 50 mačų', 'flame', 'volume', 'silver',
    '{"type": "match_count", "count": 50}'::jsonb, 250, 21),
  ('matches_100', '100 mačų', 'Sužaisk 100 mačų', 'flame', 'volume', 'gold',
    '{"type": "match_count", "count": 100}'::jsonb, 500, 22),

  ('streak_3', 'Karštas', '3 pergalės iš eilės', 'trending-up', 'streaks', 'bronze',
    '{"type": "win_streak", "count": 3}'::jsonb, 100, 30),
  ('streak_5', 'Nesustabdomas', '5 pergalės iš eilės', 'trending-up', 'streaks', 'silver',
    '{"type": "win_streak", "count": 5}'::jsonb, 250, 31),
  ('streak_10', 'Legenda', '10 pergalių iš eilės', 'trending-up', 'streaks', 'gold',
    '{"type": "win_streak", "count": 10}'::jsonb, 500, 32),

  ('tournament_5', '5 turnyrai', 'Dalyvauk 5 turnyruose', 'medal', 'tournaments', 'bronze',
    '{"type": "tournament_count", "count": 5}'::jsonb, 150, 40),
  ('tournament_winner', 'Čempionas', 'Laimėk turnyrą (1 vieta)', 'crown', 'tournaments', 'gold',
    '{"type": "tournament_win", "position": 1}'::jsonb, 500, 41),
  ('tournament_top3', 'Prizininkas', 'Pasiek 3 vietą turnyre', 'medal', 'tournaments', 'silver',
    '{"type": "tournament_top", "position": 3}'::jsonb, 250, 42),

  ('blitz_organizer', 'Organizatorius', 'Sukurk 5 Blitz lobby', 'zap', 'blitz', 'bronze',
    '{"type": "blitz_created", "count": 5}'::jsonb, 100, 50),
  ('blitz_champion', 'Blitz čempionas', 'Laimėk 3 Blitz lobby', 'zap', 'blitz', 'silver',
    '{"type": "blitz_wins", "count": 3}'::jsonb, 250, 51),

  ('multi_sport', 'Universalus', 'Sužaisk 3+ skirtingas sporto šakas', 'shuffle', 'variety', 'silver',
    '{"type": "different_sports", "count": 3}'::jsonb, 200, 60),
  ('all_modes', 'Pilnas paketas', 'Sužaisk visų mode: turnyras + treniruotė + blitz + išorinis', 'grid', 'variety', 'gold',
    '{"type": "all_modes"}'::jsonb, 500, 61),

  ('xp_1000', '1000 XP', 'Sukaupk 1000 XP', 'star', 'points', 'bronze',
    '{"type": "xp_total", "count": 1000}'::jsonb, 100, 70),
  ('xp_5000', '5000 XP', 'Sukaupk 5000 XP', 'star', 'points', 'silver',
    '{"type": "xp_total", "count": 5000}'::jsonb, 250, 71),
  ('xp_10000', '10000 XP', 'Sukaupk 10000 XP', 'star', 'points', 'gold',
    '{"type": "xp_total", "count": 10000}'::jsonb, 500, 72),

  ('level_3', 'Lygis 3', 'Pasiek lygį 3 bet kuriame sporte', 'award', 'level', 'silver',
    '{"type": "level_reached", "level": 3}'::jsonb, 200, 80),
  ('level_5', 'Elite', 'Pasiek lygį 5 bet kuriame sporte', 'award', 'level', 'gold',
    '{"type": "level_reached", "level": 5}'::jsonb, 1000, 81)
ON CONFLICT (id) DO NOTHING;
