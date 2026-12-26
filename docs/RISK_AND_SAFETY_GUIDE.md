# Risk and safety guide

## Risk levels

| Level | Meaning | Examples |
|---|---|---|
| LOW | Presentation or wording with no data-rule change. | Labels, colors, static branding. |
| MEDIUM | Affects calculations, exports, or a bounded UI flow. | Report columns, dashboard aggregation, file preview. |
| HIGH | Affects stored data, business rules, or multiple components. | Phone validation, scan forms, report SQL views, account fields. |
| CRITICAL | Could expose records, lose unsynced work, corrupt inventory, or grant unauthorized access. | RLS, auth, SQLite schema/sync, stock RPCs/triggers, destructive repairs, secrets/signing keys. |

## Files that deserve extra care

- `lib/db_schema.dart` and `SyncService`/`RecordStore` in `lib/main.dart`: changes can strand unsynced scans or overwrite an edit during merge.
- `scripts/schema_*.sql`: constraints, functions, policies and triggers affect every device/user. Applied migrations should remain unchanged; add a new migration.
- `scripts/fix_*.sql`, `scripts/undo_last_load_assign.sql`, and batch deletion functions: some can rewrite or delete real rows. Read the entire script and confirm its target data first.
- `src/supabase.js`, `src/config.supabase.js`, Android Supabase setup, and `supabase/functions/admin-user/index.ts`: authentication and credentials.
- `src/views/inventory*.js`, `src/views/outlet-stock.js`, phone `StockService`, and SQL stock functions: one-sided edits can make physical and recorded stock disagree.
- `android/app/build.gradle.kts`, `android/key.properties`, `android/app/icc-release.jks`: signing configuration. Keep passwords and keystore private and make secure backups; losing a release key can prevent updates over existing installs.

## Back up and use Git

1. Before an edit, check the working tree and create a named Git branch or commit a clean checkpoint. Review the final changed-file list and diff.
2. Keep source backup separate from database backup. Git does not back up Supabase data, signing keys, local secrets, or unsynced phone scans.
3. Use the provider's supported database backup/export and recovery process before any schema or repair action. Restore/test the backup in a non-production project if possible.
4. Preserve Android release signing material securely in an approved encrypted backup location. Do not put it in this repository or share it in chat.
5. Never run one-off repair scripts on production merely because their names sound relevant. First run read-only inspection and confirm affected rows and expected outcomes.

## Secrets and private data

`.env.local`, signing properties/keystore, deployment secrets and service/secret keys must remain private. `.env.example` documents variable names but should not be used to infer that every configured value is a secret. Public Supabase publishable keys may be shipped to clients; they rely on RLS. The Edge Function service credential and bootstrap token must stay in server-side function secrets. This documentation does not print configured values.

Avoid copying real customer names, phone numbers, ICCIDs, database rows, SMS content or tokens into examples, screenshots, test fixtures or prompts unless they are safely masked.

## Changes with cross-file consequences

- Validation: phone + website + server; all must agree.
- Local record field: Dart model + SQLite version migration + serialization + sync mapping + tests + server schema if uploaded.
- Permission: navigation + server function authorization + RLS/policies + tests as multiple roles.
- Inventory lifecycle: screen + RPC + stock unit state + movement/audit + reporting view + reconciliation.
- Returns and damaged cards: instant return to outlet stock (Returns log), Damaged list with Mark fixed (v101-v102), damaged card keeps its scan record and must be excluded from customer reports. A partial change could make a damaged card assignable again or leave a returned card stuck.
- Auth account state: profile row and Supabase Auth user must remain aligned through the Edge Function.

Do not make a high or critical production change based only on a passing client build. Review SQL separately and test using a disposable project and role-specific accounts.
