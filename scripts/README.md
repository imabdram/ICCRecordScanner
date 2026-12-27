# Scripts

Everything here is idempotent: running a file twice does no harm. Schema files end
with a `raise notice` naming the version, so a successful run is visible in the SQL
editor output.

## Order for a fresh database

1. `schema_v2_greenfield.sql` then `seed_v2.sql`
2. `schema_v5_login_only.sql`
3. `schema_v10_vouchers.sql`
4. `schema_v11_supervisor_region.sql` … in numeric order through `v102`
5. `notify pgrst, 'reload schema';`

## The inventory rules, and where they live

| Version | Rule |
|---|---|
| `v19` | inventory tables, `stock_units`, movements |
| `v35` | batches |
| `v41` | 200 cards per load |
| `v43` | `card_owner()` / `my_not_mine_count()` for the app |
| `v54` | `restore_stock` — damaged card back to stock |
| `v57` | an outlet's leaders share its stock (`can_manage_unit`) |
| `v58` | a scan may claim a warehouse card |
| `v59` | counter managers appear in `v_rep_stock_stats` with a role |
| `v60` | a load belongs to the **outlet**: holder null, outlet tagged |
| `v61` | a scan records; only the holder registers; only pool cards can be asked for |
| `v62` | `stock_issues` + `last_issue` (replaces "In hand") |
| `v63` | pool cards can be paired with their ICCID |
| `v64` | repair cards whose ICCID column held an IMSI (`imsi_to_iccid`) |
| `v65` | historical: ICCID digit-count check (superseded by `v86`) |
| `v66` | IMSI must be exactly 15 digits |
| `v79` | current list load; IMSI stays at exactly 15 digits |
| `v83` | leader adds scanned cards to stock |
| `v85` | approval adopts scanned cards |
| `v86` | ICCID is only 20 digits starting `89` with a valid Luhn digit; existing rows are left alone |
| `v91` | returned cards keep their scan/reason/scope; fixed cards return to their outlet pool; damaged/returned cards cannot be paired |
| `v96` | leaders can return cards held by reps in their scope (report_card scope checks) |
| `v97` | returned_cards carries the rep and the person who handled the return |
| `v98` | returned_cards aggregates all return movements (reason/actor survive the audit row) |
| `v99` | the five metrics add up: Total Given = Available + Scanned + Damaged + Returned |
| `v100` | a scanned pool card becomes the scanner's card (no approval); scope_stock_stats() for app totals |
| `v101` | Assigned = Available + Scanned; Returned and Damaged are current-state counters |
| `v102` | return is instant (unscanned only); damaged list with fix; returned_cards = history; damaged_cards() |
| `v104` | request order fulfilment: fulfilled column, review_card_request replacement, outlet_stock_count RPC |

`fix_return_types.sql` reinstalls report_card / report_cards / resolve_return with the enum casts; run it after v88 if v88 was ever applied last.

## One-off repairs

Run these only when the situation they name is present.

| File | Purpose |
|---|---|
| `fix_outlet_own_legacy.sql` | cards loaded before v60 still name a leader; move them to the outlet pool |
| `fix_assign_scanned_cards.sql` | give every scanned card to the rep who scanned it (makes `Unassigned scans` 0) |
| `fix_close_the_mess.sql` | one pass: delete impossible identifiers, pair IMSI-only cards, report |
| `undo_last_load_assign.sql` | remove the most recent batch, returning its scans to unassigned |
| `fix_backfill_scans.sql` | plain-SQL scan backfill for the Supabase editor |

## Checks worth keeping green

```
node tools/check-exports.mjs src     # every import resolves
node tools/test-iccid.mjs            # 24 rules for IMSI <-> ICCID
node tools/test-batch-file.mjs       # the operator's sample file parses
node tools/validate-v61.mjs          # scan rules
node tools/validate-v57.mjs          # outlet pool
node tools/validate-v91.mjs          # returned-card quarantine
node tools/validate-legacy-pool.mjs  # the legacy migration
flutter analyze --no-pub && flutter test --no-pub
```

The validators build a throwaway Postgres (PGlite), load the schema in order, and
print `n/n checks passed`.
