# Testing and deployment guide

## Checks found in this repository

The project includes Flutter tests and analysis, a Vite production build, website import/encoding checks, PostgreSQL-in-WASM migration validators, and an Edge Function test harness. A static/local pass cannot prove the hosted Supabase project has the same schema, secrets or permissions.

## Run checks locally

Run from the repository root unless a command says otherwise.

| Area | Command | What it checks |
|---|---|---|
| Website build | `npm run build` | Vite resolves and bundles the website. Output goes to generated `dist/`. |
| Website imports | `node tools/check-imports.mjs .` | Local static import graph. `scripts/README.md` also mentions older `check-exports.mjs`; confirm which script actually exists before using that older note. |
| Website text encoding | `node tools/check-encoding.mjs .` | Detects selected garbled/incorrect text encoding patterns. |
| Flutter static analysis | `flutter analyze` | Dart analyzer and lint issues. |
| Flutter tests | `flutter test` | Validation, merge and Excel export tests in `test/`. |
| SQL baseline v2 | `cd tools; npm install; node validate-pg.mjs ../scripts/schema_v2_greenfield.sql ../scripts/seed_v2.sql` | Older baseline schema/seed assertions in a local PostgreSQL emulator. |
| SQL v5/v6 | From `tools/`, run `node validate-v5.mjs ...` and `node validate-v6.mjs ...` with the exact arguments documented in root `README.md`. | Older migration checks only; does not validate the whole v85 chain. |
| Edge Function | `pwsh -File tools/test-admin-function.ps1 -Root .` | Stages, compiles and behavior-tests the local admin function against a fake admin API (inspect script before running if dependencies are missing). |

`tools/` has its own `package.json` and may need its own dependencies installed. Website and root package lockfiles are checked in. Do not run `npm install` unless dependencies are actually missing or a package change requires it.

## Checks run while preparing this guide

- `npm run build` — passed. Vite reported that the ExcelJS bundle chunk is larger than 500 kB; the build still completed successfully.
- `node tools/check-imports.mjs .` — passed; 23 modules reachable and imports resolved.
- `node tools/check-encoding.mjs .` — passed; 55 files checked.
- `flutter analyze` and `flutter test` — both were started, produced no output for an extended period, and were stopped. They are unverified, not passing or failing findings. Rerun separately in a normal Flutter development environment.
- Base SQL/seed validator — passed 24/24 behavioral checks.
- v5 login-only validator — passed 11/11 checks.
- v6 number validator — passed 8/8 checks.
- Edge Function harness — passed 49/49 checks, including simulated missing-secret behavior. The first invocation used a relative root incorrectly and failed to locate the function; rerunning with the absolute repository root passed.

These database checks cover the older v2/v5/v6 path, not the complete migration sequence through v85. They use local emulation and do not connect to or validate production. No deployment or hosted database was changed.

## Device and role checks after relevant changes

- Scanning/sync: test a fresh scan offline, reconnect, retry after failure, duplicate an already registered ICCID, refresh/pull, and confirm pending rows remain visible.
- Auth/permissions: test with one account for each role and verify both permitted and denied actions. A hidden navigation item is not a permission test.
- Inventory: use disposable stock and test request, partial approval/rejection, assignment, registration, return/write-off and reconciliation. Compare movement history with displayed balances.
- SMS totals: use test messages that include amount, commission and balance; verify only the intended amount is counted and repeated reads do not double count.

## Deployment safety

1. Review the Git diff and confirm only intended files changed.
2. Back up database and signing material through approved secure processes.
3. Reconcile the target database's installed migration state with the repository. Current docs conflict and automated validators cover only older migrations, so do not guess.
4. Review new SQL and RLS; apply first to a disposable Supabase project and run role-specific checks.
5. For the website, set only public Supabase URL/publishable key in Vercel project settings, build and preview before production promotion. Vite exposes `VITE_` variables in browser code.
6. Deploy `admin-user` separately with service credential and bootstrap secrets stored only in Edge Function secrets; follow `supabase/DEPLOY_ADMIN_FUNCTION.md`.
7. Build Android with the correct release keystore. `android/app/build.gradle.kts` reads signing configuration; keep the keystore and password properties backed up securely and out of Git.
8. Verify release behavior with test accounts and devices. Never use a production database as a schema test fixture.

The root README's deployment instructions and `scripts/README.md` migration ordering are not fully current. Resolve the migration chain and confirm actual hosted state before deployment.
