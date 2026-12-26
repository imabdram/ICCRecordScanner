# Features explained

Every database action still depends on the deployed Supabase schema being current. Client screens may hide actions, but database permissions decide whether they are allowed.

## Login, users and roles

**What:** Staff sign in with username/password. The four roles are admin, supervisor, team leader and sales rep.

**Where:** Phone: `lib/main.dart` (`AuthService`, `_AuthGate`, `LoginPage`). Website: `src/views/login.js`, `src/supabase.js`, `src/main.js`, `src/views/users.js`; privileged account actions: `supabase/functions/admin-user/index.ts`. Database: `public.users`, `v_my_profile`, RLS and user guard triggers in `scripts/schema_v2_greenfield.sql`, later role/region scripts.

**How:** Username is converted to the synthetic `@sim.local` auth address. The client signs in through Supabase Auth, then loads its linked profile. Website pages are filtered by role; database RLS and server checks limit actual data/actions. User creation, password reset and enabling/disabling go through the Edge Function because those require Auth administrator rights. A user can change their own password in Settings.

**Change safely:** Alter labels/layout in `src/views/users.js` or phone settings. Changing who may manage whom requires tracing UI, Edge Function authorization and SQL RLS/triggers together. Never trust a client role field or put the service credential in browser code. Test with accounts for each affected role.

## SIM scanning and validation

**What:** A representative scans a SIM barcode, enters customer/phone details and saves a registration.

**Where:** `lib/main.dart` (`ScannerTab`, `Validators`, `NewRecordPage`, duplicate lookup, `ScanRecord`); website office entry/edit in `src/views/records.js`; website identifier rules in `src/iccid.js`; server checks in scan triggers/constraints and later SQL scripts.

**How:** Camera capture is normalized and validated; a local duplicate lookup checks the phone. Saving inserts into SQLite first and schedules upload. The server enforces uniqueness and validity, so another phone's duplicate becomes a server rejection/status rather than silently creating a second record. Database triggers derive location/ownership from the signed-in user/profile, not just user-entered location.

**Actual rule caution:** README text says ICCID 18–22 digits, but website `src/iccid.js` accepts 19–22; its explanatory text also says “19-20” in one message. SQL migration `schema_v65_validate_digits.sql` should be inspected alongside the initial check. Don't change the shape rule in only one client. Phone primary-number validation lives in `Validators` in `lib/main.dart`; the office form and database also need matching rules.

## Offline records and synchronization

**What:** Scans can be recorded without signal and synchronized later.

**Where:** `lib/db_schema.dart` local SQLite version/table; `lib/main.dart` (`RecordStore`, `SyncService`, `AppShell`, `RecordsTab`). Server API is SQL `upload_scans` and the scan table/views.

**How:** New records enter SQLite with a sync status. `SyncService` pushes pending/failed records when online, after saves and on app lifecycle/connectivity or manual sync. It also pulls scans permitted by server RLS when records are refreshed. Server results are merged by ICCID: synced server values can replace old local copies; unsent local edits are preserved. A pull does not delete local records. A synced record is protected from ordinary local deletion/edit pathways because it is already an office record.

**Change safely:** Sync status values, merge rules, retry behavior and SQLite columns are a coupled high-risk area. Update schema version/migration and tests when local columns change. Use `test/merge_test.dart`, offline/online device checks and an authenticated test account.

## Records, exports and reports

**What:** Staff see scans within their role scope, filter records and export selected results. Supervisors/admins see summaries; outlet reports include SIM counts.

**Where:** Website `src/views/records.js`, `src/views/reports.js`, `src/views/dashboard.js`, `src/views/outlets.js`; shared queries in `src/data.js`; phone `RecordsTab` and export functions in `lib/main.dart`. SQL views include `v_scan_records`, `v_rep_scan_counts`, `v_rep_sim_report`, `v_outlet_overview` and later stock reports.

**How:** A view asks `data.js` for rows. The database applies role scope, then the page filters or aggregates the returned data and creates the screen/export. Report definitions may be in SQL as well as UI; when totals are wrong, inspect both.

## E-voucher SMS totals — README claim not found in current app source

**What:** `README.md` describes this as a phone feature, but inspection of the current `lib/main.dart` and `lib/db_schema.dart` found no SMS parser, voucher UI or local voucher table. The existence of `scripts/schema_v10_vouchers.sql` alone does not prove the app currently uses vouchers. This feature cannot be described as implemented based on the checked source.

**Where:** A database table is introduced in `scripts/schema_v10_vouchers.sql`. No corresponding phone feature was located in the current app source. `README.md` says vouchers stay on the phone while that SQL file creates a server-side `vouchers` table; reconcile these conflicting claims before developing or relying on this function.

**How:** Not verifiable from current app source. Do not assume it reads SMS, persists totals, or calculates amounts until a working implementation and tests are identified.

## Inventory requests, approvals and staff stock

**What:** Card stock is tracked one card at a time. Team leaders can request ICCID/IMSI stock, admins review, leaders allocate to reps, and scans reconcile against assignments.

**Where:** Website `src/views/inventory.js`, `inventory-requests.js`, `inventory-assign.js`, `outlet-stock.js`, `requests.js`; phone stock screens and `StockService` in `lib/main.dart`; client calls in `src/data.js`; database core `schema_v19_inventory.sql`, `schema_v20_stock_requests.sql` and later migrations through `schema_v102_return_instant_damage_list.sql`.

**How:** Requests and decisions are written through restricted database RPC functions. `stock_units` holds each unit's current status/holder/outlet; `stock_movements` records changes; scan triggers/functions connect a registration to a unit. Reports compare expected holder with the scanner. ICCID/IMSI pairing is operator-specific and must not be guessed. Latest migrations change pool ownership, returns, adoption and approval behavior, so use the current end of the migration chain, not old early-version examples.

## Returns and damaged cards (current model, v101 and v102)

**Return = reverse of assign.** A rep returns an unscanned card (or a leader in the outlet takes it back). No approval is needed. The card goes straight back to its outlet's stock and can be assigned again. The reason is optional free text. Inventory -> Returns is a read-only log: when, which card, who returned it, who handled it, the outlet and the reason.

**Damage = faulty card report.** A rep (or a leader in scope) reports the card as damaged. The reason is optional free text. It works for an unscanned card, or a scanned card within 24 hours of the scan. The card leaves the rep and waits in Inventory -> Damaged: status `damaged`, the scan link is kept, the outlet is kept. A leader marks it **fixed** (it goes back to that outlet's stock) or leaves it damaged for future reports. The old customer record stays and is marked damaged; a replacement card is a normal new scan. The Write off page was removed; damaged cards are handled on the Damaged tab.

**Scanning a card that sits in outlet stock (v100)** assigns it to the scanner and registers it directly; the "Approve cards I have scanned" request is gone. Another rep's card is recorded under the scanner but stays with its holder.

**Five metrics (v101).** Assigned = Remain + Scanned (cards the rep holds now). Remain = unscanned cards with him. Scanned = registered cards with him. Returned = cards he returned that are still in outlet stock. Damaged = cards he reported damaged that are not fixed yet. A card given to another rep counts for whoever holds it. A team leader's cards show the whole outlet; a supervisor's show the region.

## Regions, outlets and supervisor monitoring

**What:** Outlets belong to regions and regions to zones. Supervisors have an assigned region; outlet/team management and reports are scoped accordingly.

**Where:** Website `src/views/outlets.js`, `src/views/users.js`; queries in `src/data.js`; `public.zones`, `regions`, `outlets`, `users`; migrations `schema_v11`–`schema_v17` and `schema_v68_supervisor_region.sql` (inspect current final definitions).

**How:** The profile and hierarchy determine which rows RLS exposes. `v_outlet_overview` and `v_rep_sim_report` support rollups; user-write triggers reject out-of-scope assignments and record user changes in `user_audit`.

## Security and RLS

**What:** RLS is PostgreSQL's row-by-row access filter. It prevents a signed-in browser or phone from reading or changing rows outside its allowed scope.

**Where:** Policies, security-definer functions and triggers in `scripts/schema_*.sql`; browser client in `src/supabase.js`; Android Supabase client in `lib/main.dart`; privileged admin function in `supabase/functions/admin-user/index.ts`.

**Why it matters:** User-interface role checks are only convenience. A modified app can call the same endpoint directly. Any permissions change must be enforced in SQL/function code and tested against allowed and forbidden roles. Never expose a service/secret key.

## Testing a feature change

Use the relevant checks in `TESTING_AND_DEPLOYMENT_GUIDE.md`. Existing focused Flutter tests cover validation, merge behavior and Excel export. Website checks are standalone scripts in `tools/`; database and Edge Function test harnesses also exist. A local test does not prove the deployed Supabase database has the same migration set.
