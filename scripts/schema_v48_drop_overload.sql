-- =============================================================================
-- v48: remove the old request_cards overload
--
-- v47 added p_purpose, so the database now has two functions:
--   request_cards(text, integer, text[], text)
--   request_cards(text, integer, text[], text, text)
-- PostgREST cannot choose between them and answers PGRST203 "could not choose the
-- best candidate function".
--
-- Run after v47. Safe to re-run.
-- =============================================================================

drop function if exists public.request_cards(text, integer, text[], text);

do $$
begin
  if exists (
    select 1 from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = 'request_cards'
       and p.pronargs = 4
  ) then
    raise exception 'v48 failed: the 4-argument request_cards still exists';
  end if;
  raise notice 'v48 OK: only the purpose-aware request_cards remains.';
end $$;
