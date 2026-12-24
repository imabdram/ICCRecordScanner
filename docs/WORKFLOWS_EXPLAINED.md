# Business workflows explained

```mermaid
sequenceDiagram
  participant Rep as Sales representative
  participant App as Android app
  participant Local as Phone SQLite
  participant DB as Supabase database
  participant Lead as Team leader / website
  Rep->>App: Scan SIM and enter customer details
  App->>Local: Validate and save immediately
  App->>DB: Upload when signed in and online
  DB-->>App: Accepted, duplicate, or error
  Lead->>DB: View permitted records and stock reports
```

## A. Representative opens a SIM

1. Representative signs in through the login screen (`LoginPage` / `AuthService` in `lib/main.dart`).
2. `ScannerTab` reads a barcode. `Validators` checks its shape; `StockService` can check stock/assignment information online.
3. A local duplicate is looked up in `RecordStore` by ICCID. If clear, `NewRecordPage` collects required customer and number fields.
4. `RecordStore` saves the record in SQLite. `SyncService` then queues an upload. Server validation and RLS run in `upload_scans`/scan triggers.

## B. App saves a scan offline

1. The scanner form validates fields in `lib/main.dart`.
2. `RecordStore.insert()` writes the record to the local `records` table from `lib/db_schema.dart`.
3. The row is marked pending. The app can show it in Records without a network.
4. When network/auth are available, `SyncService` tries upload. Failed or duplicate results keep an explicit local status; the app does not silently discard unsent work.

## C. App synchronizes with server

1. Sync is prompted after a save, app resume/reconnect, manual sync, or Records refresh (`SyncService` in `lib/main.dart`).
2. Pending rows are sent to the `upload_scans` RPC. The database validates the user and record and returns the server outcome.
3. Accepted rows receive a server ID and synced status; duplicates/failures are marked for display/handling.
4. `pullNow()` requests rows available under RLS and merges by ICCID through `RecordStore.upsertFromServer()`.
5. Server updates replace an already-synced local copy; an unsent local edit is retained. Pull does not delete local records.

## D. Team Leader views team records and reports

1. Team leader signs into the website (`src/views/login.js`).
2. `src/main.js` loads the profile and enables role-relevant pages.
3. `src/views/records.js` or `reports.js` calls `src/data.js`.
4. Supabase views return only rows permitted by RLS; the browser applies filters and renders/downloads the result.

## E. Team Leader requests ICCID/IMSI stock

1. Leader opens Inventory Requests (`src/views/inventory-requests.js`) or the app stock workflow in `lib/main.dart`.
2. They enter/paste identifiers or a supported range/file and review the preview.
3. `src/data.js` or phone `StockService` submits identifiers using the request RPC (`submit_stock_request` for stock requests or relevant card request function).
4. SQL validates identifiers, scope, duplicates and request state, then records request/items/events.

## F. Admin approves or rejects a request

1. Admin opens Requests/Inventory (`src/views/requests.js`, `src/views/inventory.js`).
2. UI displays pending request details from a view/query in `src/data.js`.
3. Admin chooses approval or rejection and supplies any requested reason/selection.
4. The latest database review function checks role and state, records the decision and creates/updates stock atomically. Re-check `schema_v85_approve_adopts.sql` and prior migrations for the final implementation.

## G–H. Approved cards enter leader stock and are assigned to reps

1. Approval makes units available to the requester's/outlet stock according to current pool rules.
2. Leader opens outlet stock or rep assignment (`src/views/outlet-stock.js`, `inventory-assign.js`, or phone stock UI).
3. The assignment action calls an issue RPC. It checks the leader's outlet/team and card availability.
4. The transaction updates unit holder/status and writes movement/issue history. Reports derive held, scanned and remaining counts from these records.

## I. Representative scans an assigned card

1. The rep scans and files the SIM as in workflow A.
2. Server scan-to-stock logic matches ICCID or supported IMSI relationship.
3. The unit moves to registered/scanned state and links to the scan. If a different person held/scanned it, reconciliation highlights the mismatch rather than silently correcting the history.

## J. Supervisor monitors outlets and team performance

1. Supervisor profile carries a region scope.
2. `src/views/outlets.js`, dashboard and reports query `v_outlet_overview`, `v_rep_sim_report` and related views through `src/data.js`.
3. RLS and view/function rules scope the results to the supervisor's permitted region. User changes are audited by `user_audit`; inventory exceptions surface through reconciliation reports.

## Files to trace when a workflow changes

Start with the screen, follow its call into `src/data.js` or a service in `lib/main.dart`, then find the exact RPC/view/table and the latest migration that defines it. For a permissions change, inspect both UI visibility and RLS/function authorization. For offline behavior, include `lib/db_schema.dart` and merge/sync tests. For stock, inspect movement triggers and reports as well as the button action.

## Returned-card quarantine workflow (new agreed plan)

1. Rep selects a card and chooses Return, whether the card is scanned or unscanned.
2. The database removes the card from the rep immediately and writes a movement record.
3. The card becomes `returned`; it is not available for assignment and is not shown in outlet stock.
4. Team Leader opens the Returned Cards tab and checks the physical card.
5. If fixed, the Team Leader changes it to outlet-pool `issued` and it can be assigned again.
6. If unfixable, the Team Leader marks it `damaged`/write-off; it remains in damage and audit reports.
7. A scanned card keeps its scan record. Return status is inventory state, not scan deletion.

The return form requires one of three reasons: `Damaged`, `Normal return`, or `Other`. `Other` requires an explanation. Rep transfer is handled as an assignment/outlet workflow, never as a return reason.

If the card was already scanned and registered, the return is allowed only during the first 24 hours after the scan. After that window, the database rejects it.

This workflow still needs a migration, RPCs for resolve-fixed/mark-unfixable, a Returned Cards query/tab, and tests for both scanned and unscanned cards.
