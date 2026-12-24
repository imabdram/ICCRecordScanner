# ICC Record Scanner: owner's overview

## What it does

This repository contains Amtel's SIM registration system. Sales representatives use an Android app to record customer and SIM details. Staff use a browser website to manage accounts, review scans, report results and track physical SIM stock. Supabase supplies the shared online database and login service. The phone also keeps a local SQLite copy so a scan can be saved without internet.

## How the pieces connect

```mermaid
flowchart LR
  Phone[Flutter Android app] --> Local[(Phone SQLite)]
  Phone -->|signed in, upload and permitted reads| Supabase[Supabase Auth + PostgreSQL]
  Website[Vite website] -->|signed in requests; RLS filters rows| Supabase
  Website -->|account administration| Edge[admin-user Edge Function]
  Edge --> Supabase
```

`lib/main.dart` contains nearly all phone screens and behavior; `lib/db_schema.dart` defines its local database. `src/main.js` starts the website, `src/views/` contains its pages, `src/data.js` connects pages to database queries and functions, and `src/supabase.js` creates the browser client. SQL scripts in `scripts/` define the server rules. The Edge Function in `supabase/functions/admin-user/index.ts` handles account actions that need privileged credentials.

## Important correction to existing notes

The live source describes a signed-in phone using `supabase_flutter`, a push-and-pull sync service, and inventory actions; the website is also signed-in. This conflicts with stale comments in `src/config.supabase.js` that say the app is anonymous/push-only, and parts of `README.md` describe an older sync design. The implementation in `lib/main.dart` is the stronger evidence: `AuthService` signs in, `SyncService.pushNow()` uploads and `pullNow()` reads permitted scans. Treat the guides here as code inspection, not confirmation of the deployed project's current migration state.

## Login and access in plain English

Users sign in with a username and password. The clients map the username to a synthetic Supabase email ending in `@sim.local`; no mailbox is used. The public `users` row connects the auth identity to a role and work location. Roles are `admin`, `supervisor`, `team_leader`, and `sales_rep`. Website navigation hides pages that are not relevant, but PostgreSQL Row Level Security (RLS) and database functions are the real access checks. Hiding a button is not security.

The browser and phone contain public connection details by design. The account administration Edge Function uses a server-only service credential. Never put that credential in `.env.local`, a `VITE_` setting, Dart source, or a committed file. This manual intentionally does not reproduce environment values.

## Main business areas

- SIM scans: local capture, validation, duplicate checks, sync, records and reports.
- Accounts and geography: users are connected to outlets, regions and zones.
- Inventory: ICCID/IMSI card units move through outlet pools and staff assignments; database functions record their history.
- Requests and approvals: team leaders request stock and reps can ask for card or scan-related actions; authorized reviewers decide.
- E-vouchers: described in the root README as an Android SMS feature, but no voucher parser, storage or screen was found in the current `lib/main.dart` or `lib/db_schema.dart`. Treat it as unverified/outdated documentation, not a confirmed working feature.
- Auditing and reconciliation: deleted scans and stock movements are recorded; reports surface unassigned or mismatched stock.

## Owner's first steps when requesting a change

Name the screen and the business rule you want changed. Ask Codex to trace the screen through `src/data.js` or the matching phone service to the SQL function/view/table and its RLS policy. Ask whether a migration is required and what existing data could be affected. For permission, sync, validation, or stock changes, request a review and a backup plan before applying any production SQL. Test locally and never use a production deployment as the first test.

See [PROJECT_FILE_MAP.md](PROJECT_FILE_MAP.md), [WHERE_TO_EDIT_GUIDE.md](WHERE_TO_EDIT_GUIDE.md), and [TESTING_AND_DEPLOYMENT_GUIDE.md](TESTING_AND_DEPLOYMENT_GUIDE.md) for exact paths and procedures.
