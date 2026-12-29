-- =============================================================================
-- v112: an admin without an outlet can add a record for a rep
--
-- The Add record dialog lets an admin choose "Recorded by" (any active person).
-- scans_before_write still demanded that the CALLER had an outlet, so an admin
-- account with outlet_id = null (the normal case) got "Your account has no outlet
-- assigned" before the chosen rep was even looked at.
--
-- Now: filing for another person needs the TARGET to have an outlet (the card
-- belongs to the target's outlet). The caller needs an outlet only when recording
-- for himself, or for the supervisor/team-leader scope checks.
-- Roles/scopes unchanged: admin any active target; supervisor target in own zone;
-- team leader target in own outlet; everyone else refused.
--
-- Run after v111. Safe to re-run.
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
  target_zone uuid;
  my_zone     uuid;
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
      -- Filing for someone else: the TARGET owns the card, so the target needs an outlet.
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
        select r.zone_id into target_zone
          from public.regions r where r.id = my_outlet.region_id;
        select r.zone_id into my_zone
          from public.outlets o join public.regions r on r.id = o.region_id
         where o.id = me.outlet_id;
        if target_zone is null or target_zone is distinct from my_zone then
          raise exception 'You may only record scans for yourself, or for someone in your own scope'
            using errcode = '42501';
        end if;
      elsif me.role = 'team_leader' then
        if me.outlet_id is null or target.outlet_id is distinct from me.outlet_id then
          raise exception 'You may only record scans for yourself, or for someone in your own scope'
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

do $$
begin
  raise notice 'v112 OK: an admin without an outlet can add a record for a person who has one.';
end $$;
