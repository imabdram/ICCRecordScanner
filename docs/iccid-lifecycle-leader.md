# The life of one ICCID — team leader authority

The same lifecycle, redrawn with **no admin role**. The team leader of the outlet is
the authority at every step: he loads, he hands out, he approves, he repairs, he
writes off. Nobody sits above him.

## The four states

| State | Meaning | Holder | Outlet |
|---|---|---|---|
| **`issued` · pool** | received, not yet handed out | — | the leader's outlet |
| **`issued` · held** | in a rep's hand | the rep | the outlet |
| **`registered`** | sold to a customer | the rep who scanned it | the outlet |
| **damaged** | out of circulation | — | — |

Two states disappear with the admin role:

- **`in_stock`** — the warehouse existed only because an admin could load cards
  nobody owned. With no admin, every card that enters belongs to an outlet's pool.
- **`returned` (terminal)** — "returned to the company" was an admin write-off. A
  leader's return sends the card back to the pool, which is state 1 again.

---

## The diagram

```
                    TEAM LEADER LOADS
                            │
                            ▼
                 ┌─────────────────────┐
                 │  issued · the POOL  │◄──────────────┐
                 │  holder = —         │               │
                 │  outlet = his       │               │
                 └──────────┬──────────┘               │
                            │ leader assigns           │
                            ▼                          │
                 ┌─────────────────────┐               │
                 │  issued · HIS REP   │               │
                 └──┬────────┬─────────┴───────┬───────┘
                    │        │                 │
              he scans   someone else      he returns
                    │     scans it            (no approval)
                    ▼        │                 │
        ┌───────────────────┐│                 │
        │    registered     ││                 │
        │  (sold, terminal) ││                 │
        └─────────┬─────────┘│                 │
                  │          │                 │
        scan deleted (leader) │                 │
                  │          ▼                 │
                  │    recorded only,          │
                  │    card stays              │
                  │          │                 │
                  │   leader approves ─────────┘
                  │          │
                  └──────────┴──────► back in the pool

                    held by rep
                         │ leader marks damaged
                         ▼
                    ┌──────────┐
                    │ damaged  │
                    └────┬─────┘
                         │ leader repairs
                         ▼
                    back in the pool
```

---

## Who does what

| Step | Who | What the system does |
|---|---|---|
| load a delivery | **team leader** | cards enter **his outlet's pool** |
| assign | **team leader** | pool → a rep's hand |
| scan | sales rep | his own card → **registered** |
| approve a scanned card | **team leader** | pool card becomes the rep's, registered |
| approve an order | **team leader** | N pool cards go to the rep |
| return a card | sales rep | straight back to the pool, no approval |
| take cards back | **team leader** | back to the pool |
| mark damaged | sales rep | damaged, reason required |
| repair a damaged card | **team leader** | back to the pool |
| write off | **team leader** | terminal (damaged only) |
| delete a scan | **team leader** | card free to scan again |
| delete a batch | **team leader** | the cards leave inventory; scans stay |
| reports, backup | **team leader** | read-only views of his outlet |

---

## Case 1 · A delivery arrives

```
issued · holder = — · outlet = the leader's outlet
```
- every card belongs to the outlet the moment it is loaded
- it shows in **Outlet cards**, and in the picker of **every leader of that outlet**
- an IMSI file: the ICCID is derived and attached during the load

## Case 2 · He assigns a card

```
issued · holder = the rep · outlet unchanged
```
- the rep's **Last issue** becomes the size of that assignment (one row in
  `stock_issues`)
- movement: `issued → issued`, `to_user_id = rep`
- counters: **Given** +1 (first time for that card), **Remaining** +1, pool −1

## Case 3 · The rep scans his own card

```
registered · holder = him · scan attached
```
- **Remaining** −1, **Scanned** +1, **Given** unchanged
- this ICCID is now a customer's; it can never be reissued

## Case 4 · He scans a card still in the pool

```
card: unchanged (issued, no holder)
scan: recorded against him
```
- he asks his leader through **Request cards → cards I have scanned**
- leader approves → `registered`, his, scan attached
- leader rejects → the scan stays in Scan Records, flagged `≠`

## Case 5 · He scans another rep's card

```
card: unchanged, still the other rep's
scan: recorded, flagged "not yours"
```
- no approval exists for this; the leader decides by hand if it matters
- the owner sees it under **Cards of mine scanned by others**

## Case 6 · He returns a card

```
issued · holder = — · outlet kept
```
- immediately, no approval, no reason asked
- movement: `issued → returned`, reason "returned by the rep"
- **Returned** +1, **Remaining** −1, **Given** unchanged
- the leader sees it in **Inventory → Returns**, and the card is in the pool again

## Case 7 · The leader takes cards back

Same result as Case 6, from the rep's dialog or **Return all**. A scanned card is
refused: the customer owns it.

## Case 8 · The rep reports it damaged

```
damaged · holder = — · outlet cleared
```
- **Remaining** −1, **Damaged** +1, **Given** unchanged
- a reason is required; it is written on the movement

## Case 9 · The leader repairs it

```
issued · holder = — · outlet recovered
```
- back in the pool, assignable again
- **Damaged** −1
- the outlet is recovered from the card, or from the movement that took it out

## Case 10 · The leader writes it off

```
damaged (terminal)
```
- only damage is terminal now: there is no `returned` write-off, because a return
  goes back to the pool instead
- it can still be repaired later (Case 9)

## Case 11 · A batch is deleted

```
cards deleted · movements cascade · scans remain
```
- Scan Records keeps the customer rows; the card column reads *not in stock*
- the outlet's **Outlet cards** drops by the batch size

## Case 12 · A scan is deleted

```
issued · holder = the rep · scan cleared
```
- approved by the leader; the customer row disappears and the card is free again

---

## One card, end to end

`89252637900010581570`, loaded by leader Yacquub:

| # | Event | State | Holder | Given | Rem | Scan | Where |
|---|---|---|---|---|---|---|---|
| 1 | loaded | issued (pool) | — | 0 | 0 | 0 | Outlet cards 1 |
| 2 | given to Abdi | issued | Abdi | 1 | 1 | 0 | Last issue 1 |
| 3 | Abdi scans it | registered | Abdi | 1 | 0 | 1 | Scanned 1 |
| 4 | Abdi tries to return | refused — customer owns it | | | | | |
| 5 | second card, steps 1–2 | issued | Abdi | 2 | 1 | 1 | |
| 6 | Abdi returns it | issued (pool) | — | 2 | 0 | 1 | Returns |
| 7 | given to Maria | issued | Maria | 3 | 1 | 1 | Last issue 1 (Maria) |

---

## Rules that hold in every case

1. A **registered** ICCID never returns to stock — the customer owns it.
2. A card has **one holder at a time**; issuing locks the row.
3. **Given** never falls; it counts distinct cards ever issued to that person.
4. A **returned** card is `issued` with no holder — never a terminal state.
5. A **damaged** card has no holder and no outlet.
6. The **outlet never changes** when a card changes hands.
7. Every action is written to `stock_movements` with who, when and why.

---

## What this removes from the code

| Today | With leader authority |
|---|---|
| `in_stock` as a normal load result | loads always go to the leader's outlet pool |
| admin bypass in `can_manage_unit`, `issue_*`, `write_off_stock`, `restore_stock` | leaders only, scoped to their outlet |
| admin-only **Backup** and **Reports** | available to the team leader |
| admin-only **Users & Team** | leaders manage their own reps |
| `returned` as a write-off status | removed; returns go to the pool |
| an admin account exists at all | one role above reps: team leader |
