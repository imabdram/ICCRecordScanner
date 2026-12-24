# Database guide in simple English

## What is authoritative?

The SQL under `scripts/` is the repository's database history. The base is `scripts/schema_v2_greenfield.sql`, followed by `scripts/seed_v2.sql`, then the numbered migrations that alter it. The highest-numbered checked-in migration is `scripts/schema_v85_approve_adopts.sql`. Migration files are chronological changes, not independent complete schemas. Apply every required version in order to a fresh database; for an existing database, first establish its exact current version and compare safely. Do not blindly replay repair scripts or assume production is current.

The guidance conflicts: root README lists base, seed, v5 and v6; `scripts/README.md` says numeric order through v66, but later files continue through v85. Those instructions are stale/incomplete. There are gaps in numbering (for example v55/v56 are absent); do not invent missing migrations. A fresh-install chain needs validation against the SQL validators and a clean disposable database. `scripts/DEPLOY_V2.md` and existing deployment notes should be reconciled before a real deployment.

## Tables and how records relate

| Table | Plain-English contents and users | Relationships / write effects |
|---|---|---|
| `zones` | Highest geography level. | Parent of `regions`; reference data. |
| `regions` | Region names and parent zone. | Parent of `outlets`; supervisor scope may link through user region. |
| `outlets` | Work locations in a region. | Referenced by users, scans and stock; deleting is restricted where dependent records exist. |
| `users` | Application profile: auth ID, username, role, active status, outlet/team and region fields. | Links Supabase Auth identities to app data. Triggers validate role/location changes and may write `user_audit`. Do not delete casually. |
| `devices` | Present in early schema/device-era history. | v5 is titled “login only” and removes the old device/PIN model; do not assume active phone authentication uses this table. |
| `scans` | SIM registrations: ICCID, customer and phone details, rep, timestamps and stamped geography. | References user/outlet/region/zone. Unique/check rules and triggers guard writes; deletion can write `scan_deletions`; later stock triggers connect to units. |
| `vouchers` | Voucher rows introduced by `schema_v10_vouchers.sql`. | Repository describes Android SMS totals as local; confirm whether any current client writes this table before changing it. |
| `user_audit` | Who changed user profiles and what changed, created in `schema_v15_region_management.sql`. | User/location references; written by trigger; read scope is restricted. |
| `scan_deletions` | Snapshot/audit trail of removed scans, created in `schema_v7_audit.sql`. | Written by delete trigger; preserves details even when scan is gone. |
| `stock_batches` | A received delivery/batch of cards and its metadata. | Parent grouping for units; batch deletion has guarded behavior in RPC. |
| `stock_units` | One row per physical ICCID/IMSI card, its outlet/holder and state. | Connects batch, holders and scans. Triggers append movement history and scan assignment effects. Critical inventory source. |
| `stock_movements` | History of stock changes (received, issued, returned, written off, etc.). | Usually trigger/function written; audit trail, not a table to hand-edit. |
| `stock_requests`, `stock_request_items`, `stock_request_events` | Team leader requests, individual identifiers and event history (introduced in v20). | Requester/reviewer and items; submit/review RPCs update request, stock and events together. |
| `card_requests` | Requests for card actions/approval introduced in v44 and refined later. | References requester/outlet/reviewer. RPCs and policies manage lifecycle. |
| `scan_delete_requests` | Approval requests for deleting scans, introduced in v45. | Tied to scans and requester/reviewer; review RPC controls final change. |
| `stock_issues` | Later record of who was issued cards, including latest issue details (v62). | Supports assignment history and truthful balances. |
| `stock_backups` | Backup snapshots of stock created through stock backup functions (v67). | Audit/recovery aid; not a substitute for a database backup. |

### Returned cards

The agreed workflow is to use `stock_units.status = 'returned'` as a quarantine state. On return, clear the rep holder, preserve the original outlet, write a movement, and keep the card out of available outlet stock. A Team Leader must later resolve it as fixed (move to outlet-pool `issued`) or unfixable (move to `damaged`/write-off). Do not let assignment, pairing or scanning use a `returned` card. The current repository still has an older immediate-return function, so this rule is a planned follow-up migration rather than a claim that production already behaves this way.

The database return reason must be one of `damaged`, `normal_return`, or `other`; `other` requires a non-empty explanation. There is no rep-transfer return reason.

For a registered card, the return function must require `now() - scan.created_at < interval '24 hours'`; otherwise it must reject the return.

## Views, functions and triggers

- A **view** is a saved read-only query shaped like a table. Examples: `v_my_profile`, `v_scan_records`, `v_rep_scan_counts`, `v_outlet_overview`, `v_stock_by_rep`, `v_stock_unassigned`. Website `src/data.js` names these directly. Later migrations can replace a view definition.
- An **RPC function** is a named database operation clients call for a multi-step action. Examples include `upload_scans`, `receive_stock_list`, `submit_stock_request`, `review_stock_request`, `issue_stock`, `return_stock`, `review_card_request`, `adopt_scan`, and `delete_scan`. They validate and perform related updates together.
- A **trigger** is automatic database code that runs when a row is inserted/updated/deleted. Examples: scan validation/location stamping, user privilege checks, stock movement audit, scan-to-stock linking, and scan deletion audit.
- A **migration** is a numbered SQL change to the database design or rules. Existing migration history should be append-only; a new change normally gets a new migration and corresponding client update.

## RLS and role scope

Policies decide which rows a logged-in identity may see or change. The intended broad scopes documented in the base are admin (all), supervisor (their region/zone as currently defined), team leader (their outlet/team), and rep (own scans). Exact policy definitions evolve in later scripts, so inspect the final policy/function, not just a role table. Security-definer functions can bypass ordinary table checks internally; they must verify caller and target themselves.

## Safe migration order and verification

1. Make a Git commit/branch and take a database backup using the provider's supported backup/export process.
2. Identify the target database's current migration state. Never infer it from local file names alone.
3. Build a disposable local schema from base, seed, and numbered migration files in order. Review missing versions and scripts with destructive/data-repair behavior.
4. Run the PGlite schema validators in `tools/` for the paths they cover; they currently document checks only for older v2/v5/v6 paths, not proof that all v85 migrations apply.
5. Review SQL changes, constraints, triggers, grants, and RLS with an authorized database reviewer. Apply through a controlled environment only after explicit deployment approval.
6. Run integrity checks such as `scripts/audit_integrity.sql`, then verify behavior with test accounts for each role.

No production schema was inspected or changed as part of this guide. The local repository alone cannot establish which migrations are installed remotely.
