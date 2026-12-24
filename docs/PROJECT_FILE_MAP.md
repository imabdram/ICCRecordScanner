# Project file map

Paths below are relative to the repository root. Risk means risk of changing behavior, not whether a file can be opened. Generated folders such as `build/`, `dist/`, `.dart_tool/`, `node_modules/`, and `tools/node_modules/` are outputs/dependencies; do not edit them as source.

| Path | Purpose and connections | Safe to edit? | Risk |
|---|---|---:|---|
| `lib/main.dart` | Flutter app: login, validation, SQLite store, Supabase services, scanner, records, stock, requests and settings. Uses `lib/db_schema.dart`; calls SQL RPCs and views. | Yes, with Dart care | High |
| `lib/db_schema.dart` | On-device SQLite schema and version upgrades. Used by `RecordStore`. | Only with migration plan | Critical |
| `pubspec.yaml` | Flutter packages, app version, bundled logo and launcher icon settings. | Yes | Medium |
| `assets/branding/sim-manager-logo.png` | In-app branding asset declared in `pubspec.yaml`. | Yes | Low |
| `assets/icon/app_icon.png` | Launcher icon source named in Flutter icon configuration. | Yes | Low |
| `android/` | Android build setup, permissions, app identity, signing integration. `android/app/src/main/AndroidManifest.xml` includes platform permissions; `android/app/build.gradle.kts` configures builds/signing. | Carefully | High |
| `src/main.js` | Website startup, navigation and role-based page visibility. Calls view renderers and profile data. | Yes | High |
| `src/ui.js` | Shared DOM/UI helpers, icons, fields and layout conventions. | Yes | Medium |
| `src/data.js` | Website data-access layer: queries/views, RPC calls and mutations. Connects views to SQL names. | Yes, coordinate with SQL | High |
| `src/supabase.js` | Browser Supabase client, username sign-in, password changes and Edge Function calls. | Rarely | Critical |
| `src/config.supabase.js` | Public endpoint/key fallback and username mapping. Environment values are public; never add private credentials. | Carefully | High |
| `src/iccid.js` | Browser ICCID/IMSI parsing, shape checks, and operator-specific derivation. | Only with matching server rules | High |
| `src/filters.js` | Shared website filtering helpers. | Yes | Low–Medium |
| `src/views/dashboard.js` | Dashboard presentation; uses data functions. | Yes | Medium |
| `src/views/records.js` | Scan records, filters, exports, office add/edit/delete. | Yes, check SQL permissions | High |
| `src/views/users.js` | User/team management UI; works with `data.js` and `admin-user`. | Yes, check RLS and function | Critical |
| `src/views/outlets.js` | Region/outlet overview and SIM activity. | Yes | Medium |
| `src/views/reports.js` | Report tables and exports; depends on reporting views/RPCs. | Yes | Medium |
| `src/views/inventory.js` | Inventory, reconciliation and batch workflows. | Yes, check stock functions | Critical |
| `src/views/inventory-requests.js` | Team leader stock requests and review actions. | Yes, check SQL workflow | High |
| `src/views/inventory-assign.js`, `src/views/outlet-stock.js` | Assignments, staff stock detail and outlet stock pool. | Yes, check SQL workflow | Critical |
| `src/views/requests.js` | Rep requests and approvals. | Yes, check SQL workflow | High |
| `src/views/login.js`, `src/views/settings.js` | Login and user settings/password experience. | Carefully | High |
| `src/views/audit.js`, `src/views/batch-file.js`, `src/views/inventory-tools.js`, `src/views/identifier-picker.js` | Audit, file import, inventory helpers and card selection, used by larger views. | Carefully | Medium–High |
| `index.html`, `vite.config.js`, `package.json`, `web/manifest.json` | Website entry point, build and browser metadata. | Yes | Medium |
| `scripts/schema_v2_greenfield.sql` | Starting schema: geography, users, devices-era structures, scans, functions, views, triggers and policies. | Never edit deployed history casually | Critical |
| `scripts/schema_v5_login_only.sql` through `scripts/schema_v85_approve_adopts.sql` | Ordered follow-on database changes. Later scripts replace earlier functions/views and add inventory, audit, reports, approvals and fixes. | Add a reviewed migration; don't rewrite applied history | Critical |
| `scripts/schema_v86_strict_iccid.sql` | Current strict ICCID write rule: 20 digits, `89` prefix and valid Luhn; IMSI stays 15 digits. Existing rows are not rewritten because constraints are `NOT VALID`. | Review and apply as a migration | Critical |
| `scripts/seed_v2.sql` | Initial zone/region/outlet reference data. | Carefully; database contents change | High |
| `scripts/fix_*.sql` | Named one-time repair scripts; some change or remove live rows. | Only when condition is confirmed and backup exists | Critical |
| `scripts/audit_integrity.sql` | Read-only integrity checks (inspect before running any other repair). | Usually read-only | Low |
| `supabase/functions/admin-user/index.ts` | Privileged account creation, password and active-state actions; verifies caller from server-side auth/profile. | Expert review required | Critical |
| `supabase/DEPLOY_ADMIN_FUNCTION.md`, `scripts/DEPLOY_V2.md` | Deployment instructions for backend/database. | Documentation | Medium |
| `test/` | Flutter validation, merge and export tests. | Add tests alongside behavior changes | Low |
| `tools/` | Local import/encoding checks, SQL validators, function test harnesses and UI mockups. Not part of shipped app. | Yes, carefully | Medium |
| `.env.example`, `.env.local` | Environment configuration examples/local settings. `.env.local` is private local configuration and must not be copied into docs or committed. | Never expose values | Critical |
| `README.md`, `README.txt`, `docs/*.md`, `VERCEL.md` | Project notes, deployment notes and historical design docs. Some are outdated; verify against source and migration scripts. | Yes | Low |

## Feature categories and dependency chains

| Category | Main files and relationship |
|---|---|
| Android and scanning | `lib/main.dart` (camera, `Validators`, `ScanRecord`, `RecordStore`, `NewRecordPage`) → `lib/db_schema.dart` (SQLite) → `SyncService` → SQL `upload_scans`/`scans` and RLS. |
| Authentication | Android `AuthService` in `lib/main.dart`; website `src/views/login.js` → `src/supabase.js` → Supabase Auth → matching row in `public.users` and `v_my_profile`. |
| Inventory | Website inventory views → `src/data.js` → RPCs/views → `stock_batches`, `stock_units`, `stock_movements`, request tables. Phone stock UI in `lib/main.dart` also calls stock RPCs. |
| Reports | Website `src/views/reports.js`, `records.js`, `outlets.js` → `src/data.js` → SQL views/functions such as `v_scan_records`, stock and outlet reports. |
| Backend | `supabase/functions/admin-user/index.ts` → server secret → Supabase Auth admin and `public.users`; deployment notes under `supabase/`. |
| Database/security | `scripts/schema_*.sql` define tables, SQL functions, triggers, grants and RLS. `scripts/audit_integrity.sql` checks selected data relationships. |
| Test/build | Flutter `test/`, `analysis_options.yaml`, `pubspec.yaml`; website `npm run build`, `tools/check-imports.mjs`, `tools/check-encoding.mjs`; SQL/function harnesses in `tools/`. |

The repository does not have separate application source roots named `web/` or `backend/`: `web/` contains Flutter web metadata, `src/` is the Vite website, and `supabase/functions/` is the server code.
