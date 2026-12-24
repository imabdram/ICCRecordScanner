# Where to edit: owner's change guide

The table starts with the screen or behavior. For database-backed changes, a complete change often touches both the visible page and the data function or SQL migration.

| If I want to… | Where to go | What changes | Risk |
|---|---|---|---|
| Change Android logo shown in the app | `assets/branding/sim-manager-logo.png`, `pubspec.yaml` | Replace asset while keeping declared path/format | Low |
| Change Android launcher icon | `assets/icon/app_icon.png`, launcher settings in `pubspec.yaml` | Replace icon, regenerate launcher assets with Flutter tool | Medium |
| Change Android colors | `lib/main.dart` (`AppConfig` and theme) | Shared color constants/theme usage | Low–Medium |
| Change website logo | `public/amtel-logo.png`, `src/main.js` | Asset and logo path | Low |
| Change website title/branding | `index.html`, `src/main.js` | Browser title and visible brand text | Low |
| Change website layout or shared widgets | `src/ui.js`, relevant `src/views/*.js` | Presentation and interactions | Low–Medium |
| Change username sign-in behavior | `src/supabase.js`, `src/config.supabase.js`, `src/views/login.js`, `lib/main.dart`, `admin-user/index.ts` | Username normalization and synthetic email mapping | High |
| Add/edit/disable users | `src/views/users.js`, `src/data.js`, `supabase/functions/admin-user/index.ts` | Form, profile writes and Auth account state | Critical |
| Change role names or permissions | Relevant page visibility in `src/main.js`; SQL policies/functions/triggers in migrations; `admin-user/index.ts` | UI and server enforcement together | Critical |
| Change ICCID accepted length | `lib/main.dart` Validators, `src/iccid.js`, scan SQL constraints/triggers in migration chain | Keep all validation layers aligned | Critical |
| Change IMSI format or ICCID derivation | `src/iccid.js`, phone validation/stock helpers in `lib/main.dart`, `schema_v64`–`v66` and scan/stock SQL | Operator-specific identity rules | Critical |
| Change phone-number format | `lib/main.dart` Validators, office entry `src/views/records.js`, database scan constraints/triggers | Client messages and server authority | High |
| Change duplicate behavior | `lib/main.dart` duplicate checks/`SyncService`; scan unique rules and `upload_scans` SQL | Local UX and server duplicate handling | Critical |
| Change offline fields or local record storage | `lib/db_schema.dart`, `ScanRecord` and `RecordStore` in `lib/main.dart` | SQLite versioned migration plus sync mapping | Critical |
| Change when sync runs | `SyncService` and lifecycle/connectivity listeners in `lib/main.dart` | Retry timing and offline safety | Critical |
| Change conflict/merge behavior | `MergeOutcome`, `RecordStore.upsertFromServer`, merge test in `lib/main.dart`/`test/merge_test.dart` | Which copy wins during pull | Critical |
| Change scan form fields | `NewRecordPage` in `lib/main.dart`; office form `src/views/records.js`; SQL scan schema/view/RPC if stored | Screen, model, local DB, server schema | High |
| Add a dashboard statistic | `src/views/dashboard.js`, `src/data.js`, relevant SQL view/RPC | UI plus query, sometimes migration | Medium–High |
| Change scan reports/exports | `src/views/records.js`, `src/views/reports.js`, `src/data.js`; phone records/export in `lib/main.dart` | Columns, filters, export formatting and source view | Medium |
| Change outlet/team roll-up | `src/views/outlets.js`, `src/data.js`, `schema_v15_region_management.sql`, `schema_v16_sim_reports.sql` and final views | Display and scoped aggregation | High |
| Change voucher SMS parsing | Voucher parser/summary in `lib/main.dart`, SMS permissions in Android manifest, voucher tests | Match amount/message format and de-duplication | High |
| Change stock request form/import | `src/views/inventory-requests.js`, `src/data.js`, RPCs in `schema_v20`+ | Input parsing, limits and request transaction | High |
| Change admin request approval | `src/views/inventory.js`/`requests.js`, `src/data.js`, latest `review_*` SQL functions | Approval rules and stock effects | Critical |
| Change Team Leader stock assignment | `src/views/inventory-assign.js`, `src/views/outlet-stock.js`, phone stock UI in `lib/main.dart`, issue RPC migrations | Ownership and movement history | Critical |
| Change reconciliation | `src/views/inventory.js`, data queries in `src/data.js`, `v_stock_unassigned` and `reconciliation_count()` migrations | Define expected holder vs scanner | Critical |
| Change user password rules | `src/views/users.js`, `src/supabase.js`, `admin-user/index.ts` | Browser validation and server enforcement | High |
| Change Supabase project endpoint | `.env.local` or hosting environment settings; `.env.example` documents names | Public URL/key for build | High |
| Change Android app version | `pubspec.yaml` | Version/build number before release | Medium |
| Change website deployment | `vercel.json`, `VERCEL.md`, hosting settings | Build output/routing/environment | High |
| Change backend account behavior | `supabase/functions/admin-user/index.ts`, deployment doc, function tests | Privileged actions and caller checks | Critical |

## Good modification routine

1. Describe the desired behavior and who should be able to use it.
2. Ask Codex to locate the screen, data call and database rule before editing.
3. Ask whether the change needs a local SQLite migration, server SQL migration, or both.
4. Review files and risks before production database or release actions.
5. Make a Git checkpoint, implement a small change, run only the relevant checks and review the diff.
6. Test online/offline and with allowed and disallowed roles where applicable.

The change guide identifies likely locations, not a guarantee the production database already has every corresponding migration.
