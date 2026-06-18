-- QORT: partner_codes vienkartinio panaudojimo RPC
-- Paleiskite rankiniu būdu Supabase SQL Editor (vieną kartą)

CREATE OR REPLACE FUNCTION public.increment_partner_code_usage(code_arg text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE public.partner_codes
  SET used_count = used_count + 1,
      is_active = false
  WHERE code = upper(trim(code_arg));
END;
$$;

COMMENT ON FUNCTION public.increment_partner_code_usage(text) IS
  'Pažymi partnerio kodą panaudotu — deaktyvuoja po vieno naudojimo.';
