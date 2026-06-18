-- Blitz: BP skyrimas po mačo laimėjimo
CREATE OR REPLACE FUNCTION public.increment_blitz_points(
  user_id_arg uuid,
  amount integer
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE public.profiles
  SET blitz_points = COALESCE(blitz_points, 0) + amount
  WHERE id = user_id_arg;
END;
$$;

GRANT EXECUTE ON FUNCTION public.increment_blitz_points(uuid, integer) TO authenticated;
