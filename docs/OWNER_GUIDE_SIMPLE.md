# Owner’s Guide: ICC Record Scanner

## In one minute

This project helps Amtel field teams register SIM cards and keep track of stock.

- Sales representatives use an Android app to scan SIM cards and enter customer details. The app saves scans on the phone so work can continue without internet, then syncs them with the shared system.
- Office staff use a website to view records, manage users, see reports and handle inventory.
- Supabase is the online service that stores shared records and manages sign-in. Its database also checks what each user is allowed to see or change.

The system has several connected parts. A change to an important rule, such as who can see a record, may need updates in the app or website and in the database too.

## How the parts fit together

```mermaid
flowchart LR
  Phone[Android app] --> Local[Saved on phone]
  Phone --> Online[Supabase shared database]
  Website[Office website] --> Online
  Website --> Accounts[Secure account service]
  Accounts --> Online
```

The phone saves a scan locally first. When it can connect, it sends the scan to Supabase. The website reads information from Supabase and shows pages based on the signed-in user's role. A secure account service handles actions such as creating accounts and setting another user's password.

## Who uses it?

The system has four user roles:

- **Sales representative:** registers SIM cards and sees their permitted records and stock information.
- **Team leader:** manages a team and outlet stock and handles team requests.
- **Supervisor:** oversees their region and its outlets and teams.
- **Admin:** has the widest access, including managing accounts and reviewing requests.

The website may hide pages a role does not need. The database also checks access, so hiding a page alone does not protect information.

## What is in the project?

| Part | Where it lives | In everyday terms |
|---|---|---|
| Android app | `lib/` | The phone screens, scanning, saving and syncing. |
| Website | `src/` | The office pages for records, users, reports and inventory. |
| Database changes | `scripts/` | Instructions that create or update the shared database and its rules. |
| Account service | `supabase/functions/admin-user/` | Secure account actions that need special access. |
| Tests and checking tools | `test/`, `tools/` | Local checks for parts of the app, website, database scripts and account service. |
| Detailed guides | `docs/` | More information about the files, features and workflows. |

For a numbered folder and file list, start with [PROJECT_INDEX.md](PROJECT_INDEX.md). It is the table of contents for the repository.

## A few useful things to know

- **A scan saved on the phone may not be uploaded yet.** Check its sync status before reinstalling the app or changing phones.
- **Inventory is tracked card by card.** A scan, an assignment and a stock movement can be connected. Changing stock rules can affect several reports and actions.
- **Return is the reverse of assign.** A rep gives an unscanned card back; it goes straight into the outlet stock and can be given to another rep. No approval. Reason is optional typing. Inventory -> Returns is only a log of who returned what and when.
- **Damage is a faulty card.** The rep reports it (optional reason). It leaves his hand and waits in Inventory -> Damaged, out of stock. A leader marks it fixed (back to outlet stock) or leaves it damaged. A scanned card can be reported damaged only within 24 hours of the scan; its old record stays marked damaged and the rep scans a new card for the customer.
- **Numbers.** Assigned = Remain + Scanned (cards he holds now). Remain = unscanned with him. Scanned = registered with him. Returned = returned cards still in outlet stock. Damaged = damaged, not yet fixed. The old "Total Given" and "Available" labels are now Assigned and Remain. A team leader's cards show the whole outlet.
- **No approval for scanned cards.** Scanning a card that is in the outlet stock gives it to the scanner directly; the old "Approve cards I have scanned" request is gone.
- **Sign-in uses usernames.** The system connects each username to a special internal address; users do not need to use that address themselves.
- **The current ICCID rule is strict.** The app, website and v86 database migration now target a 20-digit ICCID beginning with `89` and passing the Luhn check. IMSI remains a separate 15-digit identifier. Existing database rows are not automatically rewritten by v86.
- **Scan transfer rules are enforced by v87.** ICCID and customer details can be corrected during the first 24 hours; after that, scan identity is locked. Same-region wrong-rep scans remain tied to the original stock holder for reconciliation; cross-region scans are rejected; deleted registered cards return to the outlet pool.
- **Some project notes are old.** In particular, parts of the older docs describe an earlier system. The current guides identify known conflicts. Always check the actual code and database scripts before making a change.
- **The SMS voucher feature is not confirmed in the current phone app code.** It is described in the README, but the implementation could not be located in the inspected app files.
- **Never share passwords, private keys, service credentials, signing files or real customer data in documentation or prompts.**

## Where to find more detail

| If you want to learn about… | Read this guide |
|---|---|
| The overall system and how its parts work together | [PROJECT_OVERVIEW_SIMPLE.md](PROJECT_OVERVIEW_SIMPLE.md) |
| Which files matter and what they connect to | [PROJECT_FILE_MAP.md](PROJECT_FILE_MAP.md) |
| How each major feature works | [FEATURES_EXPLAINED.md](FEATURES_EXPLAINED.md) |
| Database tables, rules, changes and access | [DATABASE_GUIDE_SIMPLE.md](DATABASE_GUIDE_SIMPLE.md) |
| Where to make common changes | [WHERE_TO_EDIT_GUIDE.md](WHERE_TO_EDIT_GUIDE.md) |
| Step-by-step work processes | [WORKFLOWS_EXPLAINED.md](WORKFLOWS_EXPLAINED.md) |
| Risky areas and how to protect the project | [RISK_AND_SAFETY_GUIDE.md](RISK_AND_SAFETY_GUIDE.md) |
| Example requests to give Codex | [CODEX_PROMPT_EXAMPLES.md](CODEX_PROMPT_EXAMPLES.md) |
| How to check changes and release safely | [TESTING_AND_DEPLOYMENT_GUIDE.md](TESTING_AND_DEPLOYMENT_GUIDE.md) |
| Numbered folder/file index | [PROJECT_INDEX.md](PROJECT_INDEX.md) |

## When you want to change something

Tell Codex what you want the software to do, and who should be able to do it. For example:

> I want team leaders to see a new stock total on their inventory page. Please find where the page gets its information, check whether the database needs a change, explain the risks, and tell me how you will check it. Do not change the live system.

For changes to access, SIM validation, offline saving or stock, ask Codex to trace the whole process before editing. These changes may affect more than one screen or file. Ask for the relevant checks and review the proposed changes before anything is applied to a live database or released to phones.

## Current check results

The database is now at migration v102. Confirm these are applied, in order: v86 (strict ICCID), v87–v91 (scan transfer, quarantine fixes), v96 (leader returns), v97–v98 (Returns names and aggregation), v99–v101 (metric definitions), v102 (instant return, damaged list, logs). `scripts/fix_return_types.sql` reinstalls report_card/report_cards/resolve_return if a v88 copy is ever installed again. Run `scripts/audit_integrity.sql` for a read-only health check. Local checks (web build, import/encoding checks, PGlite validators, Flutter analyze/tests) do not prove the live database is migrated.
