# The life of one ICCID (current model)

Authoritative as of migration **v102** (2026-12-26). Supersedes the earlier lifecycle notes.

## States

| State | Holder | Outlet | Meaning |
|---|---|---|---|
| `issued` | the rep | the outlet | the rep holds it, unscanned |
| `issued` | — | the outlet | **outlet stock** — anyone who can issue for that outlet may assign it |
| `registered` | the rep | the outlet | scanned to a customer |
| `damaged` | — | kept | reported faulty, waiting in the **Damaged** list |
| `returned` | — | kept | legacy quarantine rows only; new returns no longer use this state |

## Who does what

| Action | Who | Result |
|---|---|---|
| load a delivery | team leader / supervisor | cards enter that outlet's stock (`issued`, no holder) |
| assign | team leader (outlet), supervisor (region), admin | card to a rep; `stock_issues` row updates Last issue |
| scan | sales rep | own card or outlet-stock card: card becomes his and `registered`; another rep's card: scan recorded, card stays; unknown card: recorded, waits in Reconciliation |
| return | sales rep, or leader in scope | **instant**: back to outlet stock, logged in Returns |
| report damaged | sales rep, or leader in scope | card to Damaged list, waits for a decision |
| mark fixed | leader / supervisor / admin | damaged card back to outlet stock |
| adopt unknown scan | leader / supervisor | card created from the scan, given to the scanner, registered |
| delete a scan | leader / supervisor | card returns to outlet stock, scan removed |
| delete a batch | leader / admin | cards removed; scans stay |

## Return — reverse of assign

1. Only an **unscanned** card (`issued`, held by the rep) can be returned.
2. No approval. Optional free-text reason (saved as "Returned" when empty).
3. Movement `issued -> returned` (from the rep, actor = caller); the card is set to `issued` with no holder, outlet kept.
4. It is in **Inventory -> Returns** as a read-only log: when, ICCID, IMSI, returned from (rep or "Outlet stock"), handled by, outlet, why.
5. It can be assigned to any rep at once. If it is given to another rep, it leaves the first rep's Returned count and enters the second rep's Assigned count.

## Damage — faulty card

1. Rep or leader in scope reports damaged. Optional free-text reason.
2. Unscanned card: allowed. Scanned card: only within **24 hours** of the scan.
3. Movement `issued/registered -> damaged`; `status = damaged`, holder cleared, outlet and **scan link kept**.
4. It is in **Inventory -> Damaged** (`damaged_cards()`): reported by, outlet, why, scan flag.
5. Leader chooses:
   - **Mark fixed** -> `resolve_return('fixed')`: movement `damaged -> issued`, status `issued`, scan cleared, **back to outlet stock**; or
   - leave it damaged (stays in the list for future reports).
6. The old customer record stays marked damaged **forever** (`scans.damaged_at`, v104) — even after the card is marked fixed — and is never exported. A fixed card is a fresh card: it can be given to a new customer, and that scan is a new live record for the same ICCID (one live scan per ICCID; old damaged records stay).
7. The Write off page is removed.

## Scanning

- card in outlet stock (`issued`, no holder) -> the scan assigns it to the scanner and registers it (v100). No approval request.
- own card -> registered as before.
- another rep's card -> scan recorded under the scanner, card stays with its holder (mismatch flag).
- card not in inventory -> scan recorded, appears in Reconciliation; leader uses Add to stock / Not our card.

## The five metrics (v101)

| Metric | Meaning |
|---|---|
| **Assigned** | cards the rep holds now = Remain + Scanned |
| **Remain** | unscanned cards with him |
| **Scanned** | registered cards with him |
| **Returned** | cards he returned that are still in outlet stock (once given to another rep they leave this count) |
| **Damaged** | cards he reported damaged that are not fixed yet |

- One physical card is counted for whoever holds it; it never counts in two reps' Assigned at once.
- A team leader's cards show the **whole outlet** (`scope_stock_stats()`); a supervisor's the region; a rep's his own. App and website read the same function/view.
- The view `v_rep_stock_stats` column names: `given` = Assigned, `remaining` = Remain, `registered` = Scanned, `returned`, `damaged`.

## What changed from the older docs

- "In hand", "Last issue", "Total Given", "Available" labels are gone (Last issue exists only as a column in the view).
- Return no longer waits in quarantine and no longer needs a reason from a fixed list.
- Damage no longer needs a reason from a fixed list and no longer allows "repair" outside the Damaged tab.
- "Approve cards I have scanned" request is gone.
- The warehouse (`in_stock` as a load result) is gone (v79).
