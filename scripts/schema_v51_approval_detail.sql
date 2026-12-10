-- =============================================================================
-- v51: approvals with the detail a leader needs
--
-- The app showed "Approve 3 scanned card(s)" with no name and no cards. These two
-- functions return the whole request: who asked, from which outlet, how many,
-- which ICCIDs, the purpose and note.
--
-- Run after v50. Safe to re-run.
-- =============================================================================

create or replace function public.tl_pending_card_requests()
returns table (
  id uuid,
  kind text,
  quantity integer,
  identifiers text[],
  note text,
  purpose text,
  created_at timestamptz,
  requester_name text,
  requester_username text,
  outlet_name text
)
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select r.id, r.kind, r.quantity, r.identifiers, r.note, r.purpose,
         r.created_at,
         coalesce(rep.full_name, rep.username),
         rep.username,
         o.name
    from public.card_requests r
    join public.users rep on rep.id = r.requested_by
    left join public.outlets o on o.id = r.outlet_id
   where r.status = 'pending'
     and (
       public.is_admin()
       or rep.team_leader_id = (select id from public.current_app_user())
     )
   order by r.created_at
   limit 100;
$$;

grant execute on function public.tl_pending_card_requests() to authenticated;

create or replace function public.tl_pending_delete_requests()
returns table (
  id uuid,
  iccid text,
  created_at timestamptz,
  requester_name text,
  outlet_name text
)
language sql
security definer
set search_path = public, pg_temp
stable
as $$
  select d.id, sc.iccid, d.created_at,
         coalesce(rep.full_name, rep.username),
         o.name
    from public.scan_delete_requests d
    join public.users rep on rep.id = d.requested_by
    left join public.scans sc on sc.id = d.scan_id
    left join public.outlets o on o.id = rep.outlet_id
   where d.status = 'pending'
     and (
       public.is_admin()
       or rep.team_leader_id = (select id from public.current_app_user())
     )
   order by d.created_at
   limit 100;
$$;

grant execute on function public.tl_pending_delete_requests() to authenticated;

do $$
begin
  if to_regprocedure('public.tl_pending_card_requests()') is null then
    raise exception 'v51 incomplete: tl_pending_card_requests() missing';
  end if;
  raise notice 'v51 OK: approvals carry requester and card details.';
end $$;
