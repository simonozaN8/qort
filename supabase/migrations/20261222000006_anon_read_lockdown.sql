-- =============================================================================
-- Saugumas (G dalis): neprisijungę (anon) nebeskaito vartotojų duomenų.
--
-- Kas buvo produkcijoje (2026-12-21): SELECT politikos su USING (true) rolei
-- public, todėl su viešu anon raktu (jis yra programėlės kode) buvo galima
-- perskaityti visų vartotojų profilius (el. paštas, telefonas, gimimo data,
-- lytis), turnyrų dalyvius su mokėjimo būsenomis, įrašus, komentarus,
-- „patinka“ ir turnyrų pokalbius.
--
-- Programėlė be prisijungimo nieko iš DB neskaito (AuthGate / LoginScreen;
-- onboarding — jau prisijungus), edge funkcijos naudoja vartotojo JWT.
-- Todėl šios politikos paliekamos tik rolei authenticated. Prisijungusiems
-- niekas nesikeičia.
--
-- Pastaba: el. paštą / telefoną / gimimo datą vis dar mato bet kuris
-- prisijungęs vartotojas — tai tvarkoma atskirai (reikia peržiūrėti kliento
-- užklausas, kurios skaito visus profiles stulpelius).
-- 0005 numeris paliktas draugiškų mačų rezultatų migracijai.
-- =============================================================================

ALTER POLICY "Vieši profiliai" ON public.profiles TO authenticated;
ALTER POLICY "Public profiles" ON public.profiles TO authenticated;
ALTER POLICY "Public profiles are viewable by everyone" ON public.profiles TO authenticated;
ALTER POLICY "Public view profiles" ON public.profiles TO authenticated;

ALTER POLICY "Leisti visiems matyti dalyvius" ON public.tournament_participants TO authenticated;
ALTER POLICY "Public view participants" ON public.tournament_participants TO authenticated;
ALTER POLICY "Public read participants" ON public.tournament_participants TO authenticated;

ALTER POLICY "Visi mato chatą" ON public.tournament_chat TO authenticated;
ALTER POLICY "Public posts" ON public.posts TO authenticated;
ALTER POLICY "Public comments" ON public.comments TO authenticated;
ALTER POLICY "Public likes" ON public.likes TO authenticated;
