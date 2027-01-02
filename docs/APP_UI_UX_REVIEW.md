# SIM Registry Android App — UI/UX & Bug Review

**Date:** 2 January 2027
**Scope:** Flutter Android app (`lib/main.dart`, `lib/app_lock.dart`, `lib/update_service.dart`, `test/`)
**Method:** static code review of the main screens and flows, `flutter analyze`, `flutter test`, APK inspection
**Note:** This review is based on code and automated checks. Camera, torch, biometric unlock and APK install still need a physical-device pass.

---

## What was restored in this pass

The warm custom theme and redesigned screen layouts from v2.3.7/v2.3.8 were rolled back at the user's request. The app again uses the previous Material 3 defaults, the previous blue-grey background (`#F4F6F8`) and the previous light Material colours.

The following message changes were kept/applied on top of the restored style:

- Status text shortened: **Uploaded**, **Duplicate** / *Already registered*, **Not uploaded** / *Will retry online*, **Waiting to upload**.
- Removed the subtitle *Saved by the office; edit it there*.
- Status strip is shorter: an 8px dot instead of a 30px circle; tighter vertical padding; no subtitle where not needed.
- General banners are compact (8px vertical padding, 16px icon, 12.5px text).
- 24-hour lock message shortened to **Locked after 24 hours**.
- Universal APK is now the release default so 32-bit and 64-bit phones can both install it.

---

## P1 — Bugs worth fixing next

### 1. Me tab has no loading or failure state
**Where:** `_MeTabState._load()` (called from `initState`) and `MeTab.build()`.
**What:** The method awaits several Supabase/stock calls with no `try/catch`. If any call fails (offline, timeout, RLS error), the error becomes an unhandled async error, the page shows zeros or stale numbers, and the user sees no explanation. There is also no loading indicator on first open.
**Impact:** Users can mistake "failed to load" for "I have zero cards"; support calls follow.
**Suggested fix:** Wrap each call or the whole load in `try/catch`, keep `_loading` and `_error` state, show a compact error card with a Retry button, preserve the last good numbers on refresh failure, and add `RefreshIndicator` around the ListView.

### 2. Records tab can spin forever if the local database read fails
**Where:** `_RecordsTabState._load()` and `_pullFromServer()`.
**What:** `_loading` is only set to false after `RecordStore.instance.all()` succeeds. If the SQLite read throws, `_loading` stays true and the page stays on `CircularProgressIndicator`. `_pullFromServer(silent: true)` is also fired with `unawaited` and has a `finally` but no `catch`, so a network failure has no user-visible error path.
**Suggested fix:** Add `try/catch/finally` around `_load`, show a retry state, and catch errors in `_pullFromServer` (silent failures can remain quiet, manual pulls should show a SnackBar). Consider adding a timeout to the pull.

### 3. Search can show the wrong empty message
**Where:** `_RecordsTabState.build()`: `if (days.isEmpty)` → `'No records yet.\nScan a SIM to start.'`
**What:** `days` is built from `_filtered`. If the user has records but the search text matches none, the app says there are no records at all.
**Suggested fix:** Distinguish `_all.isEmpty` from `_filtered.isEmpty`; for a failed search show "No results for '<query>'" with a **Clear search** action, and keep the "Scan a SIM to start" text for a genuinely empty list.

### 4. Export Excel silently does nothing when there is nothing to export
**Where:** `_RecordsTabState._export()`.
**What:** `if (rows.isEmpty) return;` — the icon button is still enabled, and unknown share/file errors are uncaught. Users get no feedback when a filter returns no rows.
**Suggested fix:** Disable or dim the export action when `_filtered.isEmpty`; show a short SnackBar for empty export; wrap file creation/share in `try/catch` with a readable message; show a small progress state while building/sharing the file.

### 5. "Check for updates" has no progress feedback and can be tapped repeatedly
**Where:** `_SettingsPageState._checkUpdate()`; `showUpdateCheckDialog()` awaits `checkForUpdates()` before showing any dialog.
**What:** On a slow network the screen looks idle for several seconds. Repeated taps start multiple requests. There is no visible "checking…" state.
**Suggested fix:** Disable the tile while checking, show an inline trailing spinner or "Checking…" label, guard with a `_checkingUpdate` bool, and surface network errors in a concise dialog/SnackBar.

### 6. Torch icon can go stale when the camera restarts
**Where:** `ScannerTab` (`_torch`, `_toggleTorch`, `_openForm`/camera restart path).
**What:** `_torch` is toggled only in `_toggleTorch`. After a scan opens the record form and the scanner starts again, or after the camera stops/starts around permission or lifecycle events, the hardware torch state is not synchronised with the bool. The button can show a "flashlight on" icon while the light is actually off.
**Suggested fix:** Reset `_torch` and call `_camera.torchState`/controller state refresh whenever the camera starts or stops; use the controller's own torch state as the single source of truth. Add a UI test/device check for "torch on → scan → return to camera".

### 7. Android Back exits from Records/Me instead of returning to Scan
**Where:** `_AppShellState.build()` — no `PopScope` around the tab shell.
**What:** The bottom navigation uses an internal `_index`. On the Records or Me tab, system Back normally finishes the app instead of taking the user back to the Scan tab, which is the app's main surface.
**Suggested fix:** Wrap the Scaffold in `PopScope(canPop: _index == 0, onPopInvokedWithResult: ... setState(() => _index = 0))`; verify with Android hardware/gesture back.

### 8. Login can show raw technical exceptions
**Where:** `_LoginPageState._readable()`.
**What:** Only invalid credentials and socket errors are translated. Anything else (Supabase HTTP error, timeout, rate limit) is returned almost raw after removing `Exception: `, which is not actionable for a sales rep.
**Suggested fix:** Map common cases to short field-level messages ("Could not reach the server", "Too many attempts, try again shortly") and keep the full error for logging only.

---

## P2 — UX improvements

### 9. Records search has no clear button
A trailing clear icon when `_search.text` is non-empty saves repeated backspacing on a phone and pairs with the empty-search state fix above.

### 10. Me tab needs pull-to-refresh and a loading skeleton
Numbers from stock and requests only refresh on entering the tab or after in-page actions. Other devices/website changes can be missed. Add `RefreshIndicator` and subtle skeleton/placeholder numbers so the first load doesn't flash zero.

### 11. Forms need a keyboard "next" chain and autofill hints
New record, edit record, login and password fields rely on default `textInputAction`. Set `TextInputAction.next` on all but the last field, `done` + `onFieldSubmitted` on the last, and add `AutofillHints.username/password` (and `AutofillGroup`) so password managers work. Keep the already useful ICCID/manual scan affordance.

### 12. Mixed copy casing / terminology
Some labels are uppercase (`CUSTOMER NAME`, `PRIMARY NUMBER`, `CHANGE PASSWORD`, `APP LOCK`) while the rest of the app uses sentence case. Make all button/label copy sentence case and use "Counter Manager" consistently (some places still use the older "team leader" data key/name). Field names can also mention the networks as they do on the website: **Primary number (Amtel)** and **Backup number (Golis/Hormuud/Telesom)** if there is room; otherwise put the network in the helper line.

### 13. Sync status wording is split across two systems
The Records title uses `records | pending`, record cards use tiny labels (`duplicate`, `retry`, `pending`), and record detail uses the strip (`Uploaded`, `Duplicate`, `Not uploaded`, `Waiting to upload`). Define one status vocabulary and reuse it in the list, detail screen and accessibility labels. In particular, "Retry" describes the action, not the state — use "Not uploaded" consistently.

### 14. Record detail: edit-lock feedback can be clearer than a banner alone
The banner is now compact ("Locked after 24 hours"). Also add a small lock icon beside the disabled ICCID/customer fields or a single line under the AppBar subtitle so users understand why they cannot edit without scanning a separate message. Keep the current read-only values selectable/copyable.

### 15. Update dialog needs hierarchy
The update dialog is mostly a wall of small text. Give it a clear status headline (Update available / Up to date / Could not check), a short version line, a concise 3–5 line release-notes summary, and separate primary/secondary actions. Don't repeat full GitHub release notes if they are very long.

### 16. Empty/offline/scanner state coverage
- Scanner camera failure shows a good permission panel; make sure it is also shown when the app returns from background with the camera stopped. Add a persistent "No cards assigned" hint when `_summary.assigned == 0` so the scan screen is not just a dark camera with three zeros hidden.
- Me tab alerts are many stacked colored boxes; cap them to the two most important and let the user expand the rest.
- The "tap to see" hint appears only on the Remain tile. Either make every tile show its breakdown (Assigned/Remain/Scanned/Returned/Damaged/Not mine) or remove the hint and add a separate "View card list" button so the interaction model is consistent.

---

## Accessibility & visual polish

### 17. Synced state is colour-only
**Where:** `_StatusChip` for `SyncState.synced` returns a 14×14 green dot with no text or Semantics label.
**Impact:** Screen-reader users and users with colour-vision deficiency cannot identify uploaded records in the list. Add `Semantics(label: 'Uploaded')` and/or a small "Uploaded" text chip; keep the colour as reinforcement.

### 18. Small muted text is borderline on bright screens
**Where:** old Material palette: `AppConfig.muted = #6E7A8A` used at 11–11.5px on white. This is around the 4.5:1 boundary and is hard to read in sunlight. The previous palette was restored by request, so treat this as a careful future tweak: darken only the muted text token (for example `#5F6C7C`) without changing the page background.
Also bump the smallest labels from 11px to 12px where space allows; the app is used outdoors at counters.

### 19. Text scaling / large font sizes are untested
Many widgets use fixed heights (48–54px buttons, 30px circles, fixed-width `SizedBox` values). At Android font scale 1.3–2.0 these can overflow. Add a test pumping the main screens at `textScaler: TextScaler.linear(1.5)` and allow `FittedBox`/`Flexible` where fixed heights are unavoidable.

### 20. Release APK guardrail
v2.3.9 fixed the "App not installed" failure by making the APK universal. Add an automated post-build check to the release script that confirms `libflutter.so` exists for `arm64-v8a` and `armeabi-v7a` and that the signing certificate matches the expected SHA-256 before upload. This prevents the regression from returning.

---

## Testing gaps

1. **UI/widget tests cover only logic today (32 tests).** Add widget tests for: login at 360×800, empty Records vs empty search, status strip variants, disabled locked fields, and Me tab error/loading states.
2. **No integration/device test for the scanner path:** permission denied → grant → torch on → scan → Add record → save → scan another. This path needs a physical Android phone; include one 32-bit/older device and one 64-bit device.
3. **Update flow:** test GitHub unreachable, update available, download progress, APK install from the updater, and "install unknown apps" permission refusal.
4. **App lock:** wrong PIN lockout timer, biometric unavailable/failure, background auto-lock, rotate/relaunch.
5. **Offline sync:** create scan offline, reopen app, reconnect, verify upload and status transitions.
6. **Accessibility sweep:** TalkBack labels for status dots/chips, text scaling 1.5×, minimum touch targets, landscape orientation.
7. **Release artefact check:** automate APK ABI, signature and versionCode checks (see item 20).

---

## Suggested order

1. Fix P1 items 1–3 (Me load/error, Records loading, search empty state) — these are the most visible reliability gaps.
2. Fix export/update feedback (4–5), torch state (6), Back handling (7), login errors (8).
3. Add widget tests for those states, then the scanner/lock/sync device checklist.
4. UX polish (search clear, pull-to-refresh, forms/keyboard, copy casing), then accessibility items.
5. Add release APK guardrails before the next production release.

---

## Automated results at review time

- `flutter analyze --no-pub` — **No issues found**
- `flutter test --no-pub` — **32 tests passed**
- APK v2.3.9 verified: `arm64-v8a`, `armeabi-v7a`, `x86_64`; signing SHA-256 `a63fa5f90c933816a760ed91020545211b29913ae1438abd0aa814610a1618f8`
- No physical-device test was available for this review.
