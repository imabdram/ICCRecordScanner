-- =============================================================================
-- v113: Add record scope for the three office roles, all by the model
--
--   Counter Manager : himself + people in his outlet
--   Supervisor      : himself + people in his REGION (users.region_id, else the
--                     region of his outlet — same rule as everywhere else)
--   Admin           : anyone active with an outlet
--
-- v112 fixed admin. The supervisor still used the old zone test in the trigger
-- and the zone-based scans_insert policy, and needed his own outlet_id just to
-- know his zone — supervisors normally have no outlet (v11). Now the supervisor
-- scope is the region, works without an outlet, and the policy matches the trigger.
--
-- Run after v112. Safe to re-run.
-- =============================================================================

create or replace function public.scans_before_write()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  me          public.users;
  target      public.users;
  my_outlet   public.outlets;
  my_reg      uuid;
  target_reg  uuid;
begin
  if tg_op = 'INSERT' then
    if auth.uid() is null then
      raise exception 'A scan must be filed by a signed-in user' using errcode = '42501';
    end if;

    select * into me from public.users
     where auth_user_id = auth.uid() and active limit 1;
    if me.id is null then
      raise exception 'No active profile for this account' using errcode = '42501';
    end if;

    new.sales_rep_id := coalesce(new.sales_rep_id, me.id);

    if new.sales_rep_id = me.id then
      if me.outlet_id is null then
        raise exception 'Choose a person with an outlet as "Recorded by". Your own account has no outlet assigned.'
          using errcode = '42501';
      end if;
      select * into my_outlet from public.outlets where id = me.outlet_id;
      if my_outlet.id is null then
        raise exception 'Your account has no outlet assigned' using errcode = '42501';
      end if;
    else
      select * into target from public.users
       where id = new.sales_rep_id and active;
      if target.id is null then
        raise exception 'That person does not exist or is disabled' using errcode = '42501';
      end if;
      if target.outlet_id is null then
        raise exception 'That person has no outlet assigned' using errcode = '42501';
      end if;

      select * into my_outlet from public.outlets where id = target.outlet_id;

      if me.role = 'admin' then
        null;
      elsif me.role = 'supervisor' then
        my_reg := coalesce(me.region_id,
          (select o.region_id from public.outlets o where o.id = me.outlet_id));
        target_reg := coalesce(target.region_id, my_outlet.region_id);
        if my_reg is null or target_reg is distinct from my_reg then
          raise exception 'You may only record scans for yourself, or for someone in your own region'
            using errcode = '42501';
        end if;
      elsif me.role = 'team_leader' then
        if me.outlet_id is null or target.outlet_id is distinct from me.outlet_id then
          raise exception 'You may only record scans for yourself, or for someone in your own outlet'
            using errcode = '42501';
        end if;
      else
        raise exception 'You may only record scans for yourself, or for someone in your own scope'
          using errcode = '42501';
      end if;
    end if;

    new.created_at := coalesce(new.created_at, now());
    new.outlet_id := my_outlet.id;
    select r.zone_id, r.id into new.zone_id, new.region_id
      from public.regions r where r.id = my_outlet.region_id;
  end if;

  new.updated_at := now();
  return new;
end;
$$;

drop policy if exists scans_insert on public.scans;
create policy scans_insert on public.scans
  for insert to authenticated
  with check (
    public.is_admin()
    or sales_rep_id = (select id from public.current_app_user())
    or (
      public.my_role() = 'supervisor'
      and exists (
        select 1
          from public.users u
          join public.outlets o on o.id = u.outlet_id
         where u.id = scans.sales_rep_id
           and o.region_id = public.my_region()
      )
    )
    or (
      public.my_role() = 'team_leader'
      and exists (
        select 1 from public.users u
         where u.id = scans.sales_rep_id
           and u.outlet_id = public.my_outlet_id()
      )
    )
  );

do $$
begin
  raise notice 'v113 OK: Add record scope by outlet (Counter Manager), region (Supervisor), all (Admin).';
end $$;
