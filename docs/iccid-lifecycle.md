> **Superseded.** This is the older lifecycle note. Current model: [iccid-lifecycle-leader.md](iccid-lifecycle-leader.md) (v102: instant return, Damaged list, metrics Assigned / Remain / Scanned / Returned / Damaged).

# The life of one ICCID

Everything an ICCID can go through, in the order it normally happens. One card is
followed from the delivery to the customer, and every branch is named.

## The five states

| State | Meaning | Holder | Outlet |
|---|---|---|---|
| `in_stock` | warehouse, shared by admins | — | — |
| `issued` | in circulation: in an outlet's pool **or** in a rep's hand | pool: — · rep: him | the outlet |
| `registered` | scanned to a customer | the rep who scanned it | his outlet |
| `damaged` | written off, out of circulation | — | — |
| `returned` | returned to the company, not reusable | — | — |

Two columns decide where a card is:

```
holder_user_id = NULL and holder_outlet_id = outlet  ->  the outlet's pool
holder_user_id = a rep      and status = issued      ->  in his hand
holder_user_id = a rep      and status = registered  ->  sold to a customer
```

---

## The full diagram

```
                     LOAD
                       │
        ┌──────────────┴───────────────┐
        │                              │
   admin loads                    leader/supervisor loads
        │                              │
        ▼                              ▼
   in_stock  ◄──── no outlet ────  issued (POOL)
   (warehouse)                         │
        │                              │ assign
        └──────────────┬───────────────┘
                       ▼
                 issued (WITH A REP)
                       │
        ┌──────────────┼─────────────────┬────────────────┐
        │              │                 │                │
     he scans      someone else      he returns       he reports
        │          scans it             │             it damaged
        ▼              │                ▼                ▼
   registered          │            POOL (back)      damaged
        │              │                │                │
        │              ▼                │             repair
        │        recorded only          │                │
        │        (card stays)           │                ▼
        │              │                │          POOL (back)
        │         leader approves       │
        │              │                │
        │              ├── scan found ──┘
        │              └── no scan ─────┘
        │
   delete scan (approved)
        │
        ▼
   issued (with a rep) again
```

---

## Case 1 · A batch arrives — admin load

```
in_stock · holder = NULL · outlet = NULL
```
- group is shared: only an admin can hand these out
- counters: **Registered** unchanged, pool not shown to leaders

## Case 2 · A batch arrives — leader or supervisor load

```
issued · holder = NULL · outlet = his outlet
```
- the **outlet** owns them; any leader of that outlet can assign
- appears in **Outlet cards** and in the Assign picker
- if the file held IMSIs, each ICCID is derived and attached (v63 allows a pool card
  to be paired)

## Case 3 · Assign to a rep

```
issued · holder = rep · outlet = rep's outlet
```
- `issue_stock_by_identifier` / `issue_stock` writes `stock_issues` → that rep's
  **Last issue** becomes the count of that assignment
- movement row: `issued → issued`, `to_user_id = rep`
- **Given** +1 (first time this card goes to him), **Remaining** +1

## Case 4 · The rep scans his own card

```
registered · holder = him · scan_id = the scan
```
- the scan trigger acts because the card is already his
- **Remaining** −1, **Scanned** +1, **Given** unchanged
- the ICCID is now tied to a customer and cannot be reissued

## Case 5 · He scans a card in the pool

```
stays: issued · holder = NULL
scan: recorded against him, card untouched
```
- he asks the leader: *Request cards → cards I have scanned*
- on approval: `registered`, holder = him, scan attached
- on rejection: the scan stays in Scan Records, flagged `≠`

## Case 6 · He scans somebody else's card

```
stays: issued · holder = the other rep
scan: recorded, flagged "not yours"
```
- no approval is offered for it; the card does not move
- the owner sees it under **Settings → Cards of mine scanned by others** and in the
  app's red notice

## Case 7 · He returns a card (no approval)

```
issued · holder = NULL · outlet kept  (back in the pool)
```
- movement row `issued → returned`, reason "returned by the rep"
- **Returned** +1, **Remaining** −1, **Given** unchanged (it is lifetime)
- it appears in **Inventory → Returns** for the leader
- anyone in that outlet can assign it again → Case 3

## Case 8 · A leader takes cards back

```
issued · holder = NULL · outlet kept
```
- same result as Case 7, done from the rep's dialog or **Return all**
- scanned cards are refused (`already_scanned`): they belong to customers

## Case 9 · He reports it damaged

```
damaged · holder = NULL · outlet = NULL
```
- one tap, no approval; a reason is required
- **Remaining** −1, **Damaged** +1, **Given** unchanged
- it stops being assignable

## Case 10 · The damaged card is repaired

```
issued · holder = NULL · outlet recovered
```
- `restore_stock` recovers the outlet from the card or from its own movement (v78)
- **Damaged** −1, back in **Outlet cards**, assignable again → Case 3
- a card with no outlet at all (admin load) goes to `in_stock` instead

## Case 11 · Written off for good (website)

```
damaged  or  returned · holder = NULL · outlet = NULL
```
- `write_off_stock` from **Inventory → Write off**
- `returned` here means *returned to the company*, not to the pool
- `restore_stock` can still bring it back (Case 10)

## Case 12 · A batch is deleted

```
card rows deleted · movements cascade · scans remain
```
- Scan Records keeps the customer row; the card column reads *not in stock*
- that is why the audit reports "scans whose card was deleted"

## Case 13 · A scan is deleted (approved)

```
issued · holder = the rep · scan cleared
```
- the card is free to be scanned again; the customer row disappears

---

## One card, end to end

`89252637900010581570`, loaded by leader Yacquub on 11 Dec:

| # | Event | State | Holder | Given | Rem | Scan | Where it shows |
|---|---|---|---|---|---|---|---|
| 1 | loaded | issued | — | 0 | 0 | 0 | Outlet cards 1 |
| 2 | assigned to Abdi | issued | Abdi | 1 | 1 | 0 | Last issue 1 |
| 3 | Abdi scans it | registered | Abdi | 1 | 0 | 1 | Scanned 1 |
| 4 | Abdi returns it? | — refused: already scanned | | | | | |
| 5 | new card loaded, step 1–2 | issued | Abdi | 2 | 1 | 1 | |
| 6 | Abdi returns the new one | issued | — | 2 | 0 | 1 | Returns tab |
| 7 | leader gives it to Maria | issued | Maria | 3 | 1 | 1 | Last issue: 1 for Maria |

Step 4 is the rule that matters: **a registered ICCID never comes back into stock** —
the customer owns that number now.

---

## What every movement writes

| Transition | Movement row | Counters |
|---|---|---|
| assign | `issued → issued`, to_user | Given, Remaining, Last issue |
| scan own | `issued → registered` | Remaining −1, Scanned +1 |
| approve scanned | `issued → registered`, to_user | Remaining, Scanned |
| return | `issued → returned`, from_user, reason | Returned +1, Remaining −1 |
| damage | `issued → damaged`, reason | Damaged +1, Remaining −1 |
| restore | `damaged → issued` | Damaged −1, pool +1 |
| write off | `→ damaged` or `→ returned` | as above, no outlet |
| delete batch | rows vanish, movements cascade | counts drop |

## The invariants worth testing
1. A registered card always has a scan, and the scan's ICCID is its ICCID.
2. A card never has two holders; issuing takes a row lock.
3. `Given` never falls; it counts distinct cards ever issued to that person.
4. A returned card is `issued` with no holder — never `returned`, which is terminal.
5. A damaged card has no holder and no outlet.
6. A scanned card cannot be returned; a deleted scan cannot be re-deleted.
7. The outlet on a card never changes because it moved between hands.
