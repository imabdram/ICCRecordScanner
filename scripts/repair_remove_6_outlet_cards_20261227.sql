-- =============================================================================
-- ONE-OFF (2026-12-27): take 6 cards out of the Alla-aamin Qardho outlet stock.
--
-- These cards should not be assignable any more: they are left over from the
-- earlier return/quarantine tests. The cards are deleted from stock_units; the
-- movement log of a deleted unit goes with it (ON DELETE CASCADE), as with a
-- deleted batch.
--
-- Guarded: every ICCID below must currently be in status 'issued', with no holder,
-- in an outlet called 'Alla-aamin Qardho', and must not be scanned. If any one of
-- them is not in that state, the script stops and deletes nothing.
--
-- Safe to re-run: the second run finds 0 cards and says so.
-- =============================================================================

do $$
declare
  v_ids text[] := array[
    '89252637900010577362',
    '89252637900010581414',
    '89252637900010581364',
    '89252637900010581356',
    '89252637900010581349',
    '89252637900010579251'
  ];
  v_found integer;
  v_bad text;
  v_removed integer;
begin
  select count(*) into v_found
    from public.stock_units s
    join public.outlets o on o.id = s.holder_outlet_id
   where s.iccid = any (v_ids)
     and s.status = 'issued'
     and s.holder_user_id is null
     and o.name = 'Alla-aamin Qardho'
     and s.scan_id is null;

  if v_found = 0 then
    -- already removed (second run) or none of them are in this outlet stock
    select string_agg(s.iccid || ' (' || s.status || ')', ', ')
      into v_bad
      from public.stock_units s where s.iccid = any (v_ids);
    raise notice 'Nothing removed: the 6 cards are not in the Alla-aamin Qardho outlet stock. Still present: %',
      coalesce(v_bad, 'none');
    return;
  end if;

  if v_found <> array_length(v_ids, 1) then
    select string_agg(s.iccid || ' is ' || s.status ||
                      case when s.holder_user_id is not null then ' (held by a rep)' else '' end, ', ')
      into v_bad
      from public.stock_units s
     where s.iccid = any (v_ids)
       and not (s.status = 'issued' and s.holder_user_id is null and s.scan_id is null
                and s.holder_outlet_id = (select id from public.outlets where name = 'Alla-aamin Qardho' limit 1));
    raise exception 'Stopped: only % of 6 are clean outlet-stock cards. Not removable: %. Nothing was deleted.',
      v_found, coalesce(v_bad, 'missing');
  end if;

  delete from public.stock_units s
   using public.outlets o
   where o.id = s.holder_outlet_id
     and o.name = 'Alla-aamin Qardho'
     and s.iccid = any (v_ids)
     and s.status = 'issued'
     and s.holder_user_id is null
     and s.scan_id is null;
  get diagnostics v_removed = row_count;

  raise notice 'Removed % card(s) from the Alla-aamin Qardho outlet stock: %',
    v_removed, array_to_string(v_ids, ', ');
end $$;
