# Project index: folders and important files

All paths are relative to the repository root. This is the quick index for the current source tree. Generated folders and installed dependencies are intentionally excluded.

## 1. Root files

| Path | What it contains |
|---|---|
| `README.md` | Main project description, current ICCID/IMSI rules, architecture and commands. |
| `README.txt` | Older plain-text project note; compare with `README.md` before relying on it. |
| `pubspec.yaml` / `pubspec.lock` | Flutter packages, app version, assets and locked versions. |
| `package.json` / `package-lock.json` | Website packages and Vite commands. |
| `index.html` | Website HTML entry point. |
| `vite.config.js` / `vercel.json` | Website build and Vercel settings. |
| `.env.example` | Names of public website environment settings. |
| `.env.local` | Local environment values; keep private and never document its values. |
| `BUILD_APK.bat` | Local Android build shortcut. |
| `analysis_options.yaml` | Dart analysis and lint settings. |

## 2. Android app

| Path | Purpose |
|---|---|
| `lib/main.dart` | Main Flutter app: login, scanner, ICCID/phone validation, local records, upload/pull sync, inventory, requests, reports, settings and stock actions. |
| `lib/db_schema.dart` | Phone SQLite tables and migrations. Current local database version is defined here. |
| `assets/branding/sim-manager-logo.png` | In-app branding. |
| `assets/icon/app_icon.png` | Android launcher icon source. |
| `android/app/src/main/AndroidManifest.xml` | Android permissions and app declarations. |
| `android/app/build.gradle.kts` | Android build, version and release signing configuration. |
| `android/key.properties` | Local signing passwords/aliases when present; private, not source documentation. |
| `android/app/icc-release.jks` | Release signing key when present; private, not committed. |

## 3. Website

| Path | Purpose |
|---|---|
| `src/main.js` | Starts the site, loads the profile and controls role-based navigation. |
| `src/supabase.js` | Supabase client, username login, password changes and Edge Function calls. |
| `src/config.supabase.js` | Public endpoint/key configuration and username mapping. |
| `src/data.js` | All website queries, view reads and RPC calls. |
| `src/iccid.js` | Website ICCID/IMSI rules and IMSI-to-ICCID conversion. Current ICCID rule is 20 digits, starts `89`, valid Luhn; IMSI is 15 digits. |
| `src/ui.js` | Shared website elements and layout helpers. |
| `src/filters.js` | Shared record filters. |
| `src/views/dashboard.js` | Dashboard. |
| `src/views/records.js` | Scan records, filtering, office entry/edit/delete and exports. |
| `src/views/users.js` | Users, roles, outlets, team leaders and account actions. |
| `src/views/outlets.js` | Regional outlet and SIM activity overview. |
| `src/views/reports.js` | Reports and report exports. |
| `src/views/inventory.js` | Stock, reconciliation, batches and inventory actions. |
| `src/views/inventory-requests.js` | Team Leader inventory requests. |
| `src/views/inventory-assign.js` | Assigning cards to sales representatives. |
| `src/views/outlet-stock.js` | Outlet stock list: search, assign a card, add cards to stock. |
| `src/views/requests.js` | Card requests and approvals. |
| `src/views/login.js` / `src/views/settings.js` | Login and password/settings pages. |
| `src/views/audit.js` | Deleted-record/audit view. |
| `src/views/batch-file.js` | Batch/file parsing. |
| `src/views/inventory-tools.js` | Inventory helper operations. |
| `src/views/identifier-picker.js` | ICCID/IMSI selection and validation UI. |

## 4. Database and backend

| Path | Purpose |
|---|---|
| `scripts/schema_v2_greenfield.sql` | Base tables, scans, functions, triggers, views, grants and RLS. |
| `scripts/seed_v2.sql` | Initial zones, regions and outlets. |
| `scripts/schema_v5_login_only.sql` | Signed-in login model replacing the older device/PIN path. |
| `scripts/schema_v6_numbers.sql` through `schema_v18_require_team_leader.sql` | Number rules, audit, vouchers, region scope and team structure. |
| `scripts/schema_v19_inventory.sql` through `schema_v43_app_lookups.sql` | Stock tables, movements, batches, assignment history and app lookup functions. |
| `scripts/schema_v44_card_requests.sql` through `schema_v66_imsi_15_digits.sql` | Requests, approvals, returns, pairing and identifier validation. |
| `scripts/schema_v67_pool_reports_backup.sql` through `schema_v79_no_warehouse_region_stock.sql` | Pool ownership, region stock, supervisor views and backup/recovery helpers. |
| `scripts/schema_v80_resolve_scans.sql` through `schema_v85_approve_adopts.sql` | Reconciliation, adoption, deletion, returns and approval behavior. |
| `scripts/schema_v86_strict_iccid.sql` | Current ICCID rule: exactly 20 digits, starts `89`, valid Luhn; IMSI remains exactly 15 digits. It uses `NOT VALID` constraints so existing rows are not automatically rewritten. |
| `scripts/schema_v87_scan_transfer_guards.sql` | Enforces the 24-hour ICCID correction window, rejects cross-region scans, registers same-region wrong-rep scans while preserving the stock holder, and returns deleted registered cards to the outlet pool. |
| `scripts/schema_v88_return_quarantine.sql` | Historical quarantine state; superseded by v102 (return is instant, damage waits for fix). |
| `scripts/schema_v89_integrity_guards.sql` | Blocks unsafe outlet deletion and adds duplicate, location-gap and audit-gap checks. |
| `scripts/schema_v90_assignment_status_guard.sql` | Blocks duplicate/invalid assignments; only fixed issued cards can be assigned again. |
| `scripts/fix_*.sql` | One-off data repairs. Use only after checking the exact problem and backing up data. |
| `scripts/audit_integrity.sql` | Read-only stock and scan integrity checks. |
| `supabase/functions/admin-user/index.ts` | Secure account creation, password, enable/disable and bootstrap actions. |
| `supabase/DEPLOY_ADMIN_FUNCTION.md` | Edge Function deployment notes. |

## 5. Tests and tools

| Path | Purpose |
|---|---|
| `test/validation_test.dart` | Flutter validation tests, including strict ICCID and separate IMSI rules. |
| `test/merge_test.dart` | Local/server record merge behavior. |
| `test/excel_export_test.dart` | Export behavior. |
| `tools/check-imports.mjs` | Website import graph check. |
| `tools/check-encoding.mjs` | Text encoding check. |
| `tools/test-iccid.mjs` | Website ICCID/IMSI checks. |
| `tools/test-batch-file.mjs` | Batch file parser checks. |
| `tools/validate-pg.mjs` | Base schema/seed validator. |
| `tools/validate-v5.mjs`, `tools/validate-v6.mjs`, `tools/validate-v86.mjs` | Migration behavior validators. |
| `tools/test-admin-function.mjs` and `tools/test-admin-function.ps1` | Edge Function behavior tests. |
| `tools/mockup*.py` | Screen mockup generators; not deployed code. |

## 6. Documentation

| Path | Use it for |
|---|---|
| `docs/OWNER_GUIDE_SIMPLE.md` | Short owner summary and links. |
| `docs/PROJECT_OVERVIEW_SIMPLE.md` | Architecture and current-state notes. |
| `docs/PROJECT_FILE_MAP.md` | Detailed file responsibilities and risks. |
| `docs/FEATURES_EXPLAINED.md` | Feature-by-feature explanation. |
| `docs/DATABASE_GUIDE_SIMPLE.md` | Tables, migrations, functions, triggers and RLS. |
| `docs/WHERE_TO_EDIT_GUIDE.md` | Where common changes belong. |
| `docs/WORKFLOWS_EXPLAINED.md` | Business workflows. |
| `docs/RISK_AND_SAFETY_GUIDE.md` | Sensitive files and safe-change rules. |
| `docs/CODEX_PROMPT_EXAMPLES.md` | Prompts for future changes. |
| `docs/TESTING_AND_DEPLOYMENT_GUIDE.md` | Local checks, release and deployment safety. |
| `docs/PLAN_SUPABASE_GREENFIELD.md` | Historical Supabase design plan. |
| `docs/HIERARCHY.md`, `docs/SCAN_RECORDS.md` | Historical notes; parts describe retired designs. |

## Current status notes

The current working tree includes strict ICCID validation and the v87 scan/transfer guards. The intended ICCID rule is 20 digits beginning with `89` and a valid Luhn check digit. IMSI remains exactly 15 digits. v86 does not rewrite old invalid rows; it blocks new invalid writes. Confirm v86 and v87 are applied to the target database before relying on these rules there.

| `scripts/schema_v99_metrics_add_up.sql` .. `schema_v102_return_instant_damage_list.sql` | Final metrics definitions (Assigned / Remain / Scanned / Returned / Damaged), scan claims the pool card, instant return, damaged list and Returns log. v100–v102 are the current head. |
