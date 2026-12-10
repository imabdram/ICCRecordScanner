-- =============================================================================
-- v50: request_cards had a variable named the same as the column
--
--   id uuid;
--   insert ... returning id into id;   -- 42702: column reference "id" is ambiguous
--
-- The variable is now v_id, so RETURNING id is unambiguous.
--
-- Run after v49. Safe to re-run.
-- =============================================================================

create or replace function public.request_cards(
  p_kind text,
  p_quantity integer,
  p_identifiers text[] default '{}',
  p_note text default null,
  p_purpose text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me    public.users;
  v_id  uuid;
begin
  select * into me from public.users where auth_user_id = auth.uid() and active limit 1;
  if me.id is null then
    raise exception 'No active profile' using errcode = '42501';
  end if;
  if me.role <> 'sales_rep' then
    raise exception 'Only a sales rep asks for cards' using errcode = '42501';
  end if;
  if p_kind not in ('wait', 'scan') then
    raise exception 'Kind must be wait or scan' using errcode = '22023';
  end if;
  if p_kind = 'scan' and coalesce(array_length(p_identifiers, 1), 0) = 0 then
    raise exception 'Scan or pick at least one card' using errcode = '22023';
  end if;

  if exists (
    select 1 from public.card_requests r
     where r.requested_by = me.id and r.status = 'pending'
  ) then
    raise exception 'You already have a request waiting for your team leader'
      using errcode = '22023';
  end if;

  insert into public.card_requests (requested_by, outlet_id, kind, quantity, identifiers, note, purpose)
  values (
    me.id, me.outlet_id, p_kind,
    greatest(coalesce(p_quantity, 1), 1),
    coalesce(p_identifiers, '{}'),
    p_note,
    p_purpose
  )
  returning card_requests.id into v_id;

  return v_id;
end;
$$;

grant execute on function public.request_cards(text, integer, text[], text, text) to authenticated;

do $$
begin
  raise notice 'v50 OK: request_cards can insert without ambiguity.';
end $$;
