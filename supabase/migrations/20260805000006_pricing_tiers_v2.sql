-- =============================================================================
-- QORT: Blitz kainų tier'ai v2 (pagal VIETAS)
-- 0–4: nemokamai | 5–8: 10€ | 9–16: 15€
-- Paleiskite SQL Editor → Run
-- =============================================================================

DELETE FROM public.blitz_pricing_tiers;

INSERT INTO public.blitz_pricing_tiers
  (min_participants, max_participants, price_eur, is_active, display_order)
VALUES
  (0, 4, 0, true, 1),
  (5, 8, 10, true, 2),
  (9, 16, 15, true, 3);
