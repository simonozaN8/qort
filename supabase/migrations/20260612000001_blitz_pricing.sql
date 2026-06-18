-- =============================================================================
-- QORT Blitz: kainodara (kūrėjas moka), mokėjimo laukai ant blitz_lobbies
-- Paleiskite rankiniu būdu Supabase SQL Editor (vieną kartą)
-- =============================================================================

-- 1. blitz_lobbies — mokėjimo laukai
ALTER TABLE public.blitz_lobbies
  ADD COLUMN IF NOT EXISTS payment_status text DEFAULT 'unpaid',
  ADD COLUMN IF NOT EXISTS payment_code text,
  ADD COLUMN IF NOT EXISTS paid_at timestamptz,
  ADD COLUMN IF NOT EXISTS paid_by uuid REFERENCES public.profiles(id),
  ADD COLUMN IF NOT EXISTS pricing_tier_id uuid,
  ADD COLUMN IF NOT EXISTS price_paid_eur numeric DEFAULT 0;

COMMENT ON COLUMN public.blitz_lobbies.payment_status IS
  'free | unpaid | paid — kūrėjo lobby mokestis';

-- 2. blitz_pricing_tiers
CREATE TABLE IF NOT EXISTS public.blitz_pricing_tiers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  min_participants integer NOT NULL,
  max_participants integer,
  price_eur numeric NOT NULL DEFAULT 0,
  is_active boolean DEFAULT true,
  display_order integer DEFAULT 0,
  created_at timestamptz DEFAULT now(),
  created_by uuid REFERENCES public.profiles(id),
  CONSTRAINT chk_blitz_pricing_min_max CHECK (
    max_participants IS NULL OR max_participants >= min_participants
  )
);

CREATE INDEX IF NOT EXISTS idx_blitz_pricing_active
  ON public.blitz_pricing_tiers (is_active);

CREATE INDEX IF NOT EXISTS idx_blitz_pricing_order
  ON public.blitz_pricing_tiers (display_order);

-- FK pricing_tier_id (po lentelės sukūrimo)
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.table_constraints
    WHERE constraint_schema = 'public'
      AND table_name = 'blitz_lobbies'
      AND constraint_name = 'blitz_lobbies_pricing_tier_id_fkey'
  ) THEN
    ALTER TABLE public.blitz_lobbies
      ADD CONSTRAINT blitz_lobbies_pricing_tier_id_fkey
      FOREIGN KEY (pricing_tier_id)
      REFERENCES public.blitz_pricing_tiers (id)
      ON DELETE SET NULL;
  END IF;
END $$;

-- 3. RLS
ALTER TABLE public.blitz_pricing_tiers ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "anyone_read_blitz_pricing" ON public.blitz_pricing_tiers;
CREATE POLICY "anyone_read_blitz_pricing" ON public.blitz_pricing_tiers
  FOR SELECT TO authenticated
  USING (true);

DROP POLICY IF EXISTS "super_admin_manage_blitz_pricing" ON public.blitz_pricing_tiers;
CREATE POLICY "super_admin_manage_blitz_pricing" ON public.blitz_pricing_tiers
  FOR ALL TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.profiles
      WHERE id = auth.uid() AND is_super_admin = true
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.profiles
      WHERE id = auth.uid() AND is_super_admin = true
    )
  );

-- 4. Numatytieji tier'ai (tik jei lentelė tuščia)
INSERT INTO public.blitz_pricing_tiers (
  min_participants, max_participants, price_eur, display_order
)
SELECT 0, 4, 0, 1
WHERE NOT EXISTS (SELECT 1 FROM public.blitz_pricing_tiers WHERE display_order = 1);

INSERT INTO public.blitz_pricing_tiers (
  min_participants, max_participants, price_eur, display_order
)
SELECT 5, NULL, 10, 2
WHERE NOT EXISTS (SELECT 1 FROM public.blitz_pricing_tiers WHERE display_order = 2);

-- 5. Helper — kaina pagal dalyvių / max slots skaičių
CREATE OR REPLACE FUNCTION public.get_blitz_pricing_tier(participant_count integer)
RETURNS public.blitz_pricing_tiers
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT *
  FROM public.blitz_pricing_tiers
  WHERE is_active = true
    AND min_participants <= participant_count
    AND (max_participants IS NULL OR max_participants >= participant_count)
  ORDER BY display_order ASC
  LIMIT 1;
$$;

GRANT EXECUTE ON FUNCTION public.get_blitz_pricing_tier(integer) TO authenticated;

COMMENT ON FUNCTION public.get_blitz_pricing_tier(integer) IS
  'Grąžina aktyvų Blitz kainų tier pagal dalyvių skaičių (max_participants lobby).';
