# Prompts you can give Codex

Copy a prompt and replace the bracketed details. For important changes, ask for a plan and risk review before authorizing any production or release action.

## Add a column to Team Leader inventory

> I want the Team Leader inventory page to show [column]. First trace the existing page, data query, database view/table and RLS rules. Explain where the value comes from, whether a migration is needed, and what could break. Do not change production. Then implement the local code and any migration file, add or update focused checks, and summarize the exact files changed.

## Change ICCID or phone validation

> I want [precise new validation rule]. Find every implementation in the Android app, website and PostgreSQL, including duplicate checks and stock import. Tell me how existing records are affected and propose a safe migration. Do not apply it to production. After I approve the plan, update all layers and run the relevant validation tests.

## Add a report statistic

> Add [statistic] to [dashboard/report] for [roles/date range]. Trace the current report queries and scope rules first. Explain whether this can be calculated from current data or needs a SQL view/migration. Implement without weakening RLS and test with representative roles.

## Change permissions

> I want [role] to be able to [action] on [records/scope]. Inspect the UI, data calls, Edge Function and final database policies/functions. List allowed and forbidden cases and propose the SQL change. Do not deploy or apply production SQL. Implement the local change only after I approve the design, then test both allowed and denied access.

## Change offline synchronization

> I want synchronization to [desired behavior]. Trace SQLite schema/versioning, `RecordStore`, push/pull, conflict resolution and server upload rules. Explain how this preserves pending scans and handles duplicates. Implement with tests for offline, retry and conflict cases; do not delete or overwrite any user data.

## Change stock workflow

> I want [specific stock transition]. Trace the screen, RPC, stock unit state, movement history, approvals and reports. Explain how to prevent duplicate issue/return and inventory mismatch. Propose the migration and test plan before any production change.

## Fix a bug

> The observed problem is [steps and result]. Find the responsible screen-to-database path and reproduce it locally if possible. Separate existing issues from changes you make. Fix the smallest underlying cause and run only the relevant checks. Do not deploy.

## Make a visual change

> Change [screen] so it looks/behaves like [description]. Keep the current data and permission behavior. Identify the exact component and shared styles first, make the UI change, and tell me how to preview it.

## Request a review only

> Review the proposed change [branch/files]. Do not edit anything. Look especially for data loss, permission bypass, offline sync problems, inventory inconsistencies and missing tests. Report findings with file paths and severity.

## Safe approval wording

After reviewing a plan, you can authorize a bounded action such as: “Proceed with the local code and migration file changes you described. Do not run the migration against any hosted database or deploy.” A production migration, release, or publication is a separate action and should name the exact target and backup/rollback plan.
