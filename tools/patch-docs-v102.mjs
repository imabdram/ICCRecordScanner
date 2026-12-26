// Docs: bring the guides in line with v101/v102 (instant return, damaged list, Assigned/Remain).
import { readFileSync, writeFileSync } from 'node:fs';

const read = (f) => readFileSync(f, 'utf8').replace(/\r\n/g, '\n');
const write = (f, t) => writeFileSync(f, t, 'utf8');

function replaceBetween(file, startMarker, endMarker, replacement, includeEnd = true) {
  let t = read(file);
  const a = t.indexOf(startMarker);
  if (a < 0) throw new Error(file + ': start not found: ' + startMarker);
  let b = endMarker ? t.indexOf(endMarker, a) : -1;
  if (endMarker && b < 0) throw new Error(file + ': end not found: ' + endMarker);
  if (b < 0) b = t.length;
  if (!includeEnd) b = b - 1;
  t = t.slice(0, a) + replacement + '\n' + t.slice(b);
  write(file, t);
  console.log('updated ' + file);
}

// ------------------------------------------------------------- FEATURES ----
replaceBetween(
  'docs/FEATURES_EXPLAINED.md',
  '## Returned-card quarantine (agreed business rule; implementation pending)',
  '## Regions, outlets and supervisor monitoring',
  `## Returns and damaged cards (current model, v101 and v102)

**Return = reverse of assign.** A rep returns an unscanned card (or a leader in the outlet takes it back). No approval is needed. The card goes straight back to its outlet's stock and can be assigned again. The reason is optional free text. Inventory -> Returns is a read-only log: when, which card, who returned it, who handled it, the outlet and the reason.

**Damage = faulty card report.** A rep (or a leader in scope) reports the card as damaged. The reason is optional free text. It works for an unscanned card, or a scanned card within 24 hours of the scan. The card leaves the rep and waits in Inventory -> Damaged: status \`damaged\`, the scan link is kept, the outlet is kept. A leader marks it **fixed** (it goes back to that outlet's stock) or leaves it damaged for future reports. The old customer record stays and is marked damaged; a replacement card is a normal new scan. The Write off page was removed; damaged cards are handled on the Damaged tab.

**Scanning a card that sits in outlet stock (v100)** assigns it to the scanner and registers it directly; the "Approve cards I have scanned" request is gone. Another rep's card is recorded under the scanner but stays with its holder.

**Five metrics (v101).** Assigned = Remain + Scanned (cards the rep holds now). Remain = unscanned cards with him. Scanned = registered cards with him. Returned = cards he returned that are still in outlet stock. Damaged = cards he reported damaged that are not fixed yet. A card given to another rep counts for whoever holds it. A team leader's cards show the whole outlet; a supervisor's show the region.
`,
  true,
);

{
  let t = read('docs/FEATURES_EXPLAINED.md');
  t = t.replace('and later migrations through `schema_v85_approve_adopts.sql`', 'and later migrations through `schema_v102_return_instant_damage_list.sql`');
  write('docs/FEATURES_EXPLAINED.md', t);
}

// ------------------------------------------------------------- WORKFLOWS ---
{
  let t = read('docs/WORKFLOWS_EXPLAINED.md');
  const a = t.indexOf('## Returned-card quarantine workflow (new agreed plan)');
  if (a < 0) throw new Error('workflows section not found');
  t = t.slice(0, a) + `## Return and damaged-card workflow (current model)

**Return (instant).**
1. Rep opens Me -> Return a card, or a leader opens the rep's dialog and returns the card. Only an unscanned card (status \`issued\` held by that rep) can be returned.
2. The database writes a \`returned\` movement (from the rep, actor = caller, optional reason) and sets the card to \`issued\` with no holder, keeping the outlet. It is back in the outlet stock at once.
3. No approval, no quarantine. Another leader of that outlet can assign it again.
4. Inventory -> Returns shows the read-only log; Inventory -> Damaged does not change.

**Damage (waits for a decision).**
1. Rep reports damaged (optional free-text reason), or a leader does it for a card in his outlet/region. An unscanned card is allowed; a scanned card only within 24 hours of the scan.
2. The database writes a \`damaged\` movement and sets status \`damaged\`, clears the holder, keeps the outlet and the scan link.
3. Inventory -> Damaged lists it. A leader either marks it **fixed** (\`resolve_return('fixed')\`: status \`issued\`, scan cleared, back in outlet stock) or leaves it damaged (stays for reports).
4. The old scan record stays and is marked damaged; the rep scans the replacement card as a normal new scan.

**Scanning without approval.** If the scanned card is in the outlet stock (no holder), the scan makes it the scanner's card and registers it (v100). If it is held by another rep, the scan is recorded under the scanner and the card stays with its holder. A scan of a card not in inventory goes to Reconciliation for the leader.
`;
  write('docs/WORKFLOWS_EXPLAINED.md', t);
  console.log('updated docs/WORKFLOWS_EXPLAINED.md');
}

// ------------------------------------------------------------- OWNER -------
{
  let t = read('docs/OWNER_GUIDE_SIMPLE.md');
  const a = t.indexOf('- **Returned cards are planned to use quarantine.**');
  const b = t.indexOf('- **Sign-in uses usernames.**');
  if (a < 0 || b < 0) throw new Error('owner bullets not found');
  t = t.slice(0, a) + `- **Return is the reverse of assign.** A rep gives an unscanned card back; it goes straight into the outlet stock and can be given to another rep. No approval. Reason is optional typing. Inventory -> Returns is only a log of who returned what and when.
- **Damage is a faulty card.** The rep reports it (optional reason). It leaves his hand and waits in Inventory -> Damaged, out of stock. A leader marks it fixed (back to outlet stock) or leaves it damaged. A scanned card can be reported damaged only within 24 hours of the scan; its old record stays marked damaged and the rep scans a new card for the customer.
- **Numbers.** Assigned = Remain + Scanned (cards he holds now). Remain = unscanned with him. Scanned = registered with him. Returned = returned cards still in outlet stock. Damaged = damaged, not yet fixed. The old "Total Given" and "Available" labels are now Assigned and Remain. A team leader's cards show the whole outlet.
- **No approval for scanned cards.** Scanning a card that is in the outlet stock gives it to the scanner directly; the old "Approve cards I have scanned" request is gone.
` + t.slice(b);

  const c = t.indexOf('## Current check results');
  if (c >= 0) {
    t = t.slice(0, c) + `## Current check results

The database is now at migration v102. Confirm these are applied, in order: v86 (strict ICCID), v87–v91 (scan transfer, quarantine fixes), v96 (leader returns), v97–v98 (Returns names and aggregation), v99–v101 (metric definitions), v102 (instant return, damaged list, logs). \`scripts/fix_return_types.sql\` reinstalls report_card/report_cards/resolve_return if a v88 copy is ever installed again. Run \`scripts/audit_integrity.sql\` for a read-only health check. Local checks (web build, import/encoding checks, PGlite validators, Flutter analyze/tests) do not prove the live database is migrated.
`;
  }
  write('docs/OWNER_GUIDE_SIMPLE.md', t);
  console.log('updated docs/OWNER_GUIDE_SIMPLE.md');
}

// ------------------------------------------------------------- DATABASE ----
replaceBetween(
  'docs/DATABASE_GUIDE_SIMPLE.md',
  '### Returned cards',
  '## Views, functions and triggers',
  `### Returns and damaged cards (v101 and v102)

**Return.** \`report_card(card, 'returned', reason?)\` accepts only an unscanned card held by the caller, or a card in the caller's outlet/region for a leader. It writes a \`stock_movements\` row with \`to_status = 'returned'\` (\`from_user_id\` = the rep, \`actor_name\` = who pressed it, optional reason) and sets \`stock_units\` back to \`issued\` with \`holder_user_id = null\`, keeping \`holder_outlet_id\`. No approval, no quarantine status. \`returned_cards(limit)\` is the history log (latest \`returned\` movement per card, scoped by RLS rules in the function).

**Damage.** \`report_card(card, 'damaged', reason?)\` accepts a card in \`issued\` or \`registered\` state (a scanned card only when \`now() - scan.created_at < interval '24 hours'\`). It writes a \`damaged\` movement, sets \`status = 'damaged'\`, clears the holder, keeps the outlet and the scan link. \`damaged_cards(limit)\` lists the current damaged cards. \`resolve_return(card, 'fixed'|'unfixable', reason?)\` works only on a card with status \`damaged\`: \`fixed\` writes a movement back to \`issued\` (scan cleared, outlet kept, assignable again); \`unfixable\` leaves it damaged.

**Metrics (v101).** \`v_rep_stock_stats\`: \`given = held\` (Assigned), \`remaining\` (Remain), \`registered\` (Scanned), \`damaged\` = currently damaged and reported by that rep, \`returned\` = cards that rep returned which are still \`issued\` with no holder. Assigned = Remain + Scanned. \`scope_stock_stats()\` sums them for the caller's role (rep, outlet, region, all).

**Scanning (v100).** A scan of a card with no holder in the outlet stock assigns it to the scanner and registers it directly. A scan of another rep's card is recorded under the scanner and the card stays with its holder. Scans of cards not in inventory wait in Reconciliation.

`,
  true,
);

// ------------------------------------------------------------- OVERVIEW ----
{
  let t = read('docs/PROJECT_OVERVIEW_SIMPLE.md');
  t = t.replace('ICCID/IMSI card units move through outlet pools and staff assignments', 'ICCID/IMSI card units move through outlet stock and staff assignments');
  t = t.replace('- E-vouchers: described in the root README as an Android SMS feature, but no voucher parser, storage or screen was found in the current `lib/main.dart` or `lib/db_schema.dart`. Treat it as unverified/outdated documentation, not a confirmed working feature.', '- E-vouchers: removed from the app (commit `1adae69`); no voucher screen, parser or SMS permission remains. Old notes in the README are historical.');
  write('docs/PROJECT_OVERVIEW_SIMPLE.md', t);
  console.log('updated docs/PROJECT_OVERVIEW_SIMPLE.md');
}

// ------------------------------------------------------------- INDEX -------
{
  let t = read('docs/PROJECT_INDEX.md');
  t = t.replace('| `src/views/outlet-stock.js` | Outlet stock pool and assignments. |', '| `src/views/outlet-stock.js` | Outlet stock list: search, assign a card, add cards to stock. |');
  if (!t.includes('schema_v102_return_instant_damage_list.sql')) {
    const marker = t.lastIndexOf('\n');
    t += `\n| \`scripts/schema_v99_metrics_add_up.sql\` .. \`schema_v102_return_instant_damage_list.sql\` | Final metrics definitions (Assigned / Remain / Scanned / Returned / Damaged), scan claims the pool card, instant return, damaged list and Returns log. v100–v102 are the current head. |
`;
  }
  write('docs/PROJECT_INDEX.md', t);
  console.log('updated docs/PROJECT_INDEX.md');
}

// ------------------------------------------------------------- README ------
{
  let t = read('README.md');
  const a = t.indexOf('## E-voucher (app only)');
  const b = t.indexOf('### SIM cards opened');
  if (a >= 0 && b > a) {
    t = t.slice(0, a) + `## E-voucher (removed)

The SMS voucher sheet and its permission were removed from the app in commit \`1adae69\`. The old description below this line in history is obsolete; no voucher code or SMS permission remains.
` + t.slice(b);
  }
  t = t.replace('4. `scripts/schema_v6_numbers.sql` — primary number must be `71xxxxxxx`',
    '4. `scripts/schema_v6_numbers.sql` — primary number must be `71xxxxxxx`\n\nThen continue in numeric order through **v102** (`scripts/schema_v102_return_instant_damage_list.sql`); see `scripts/README.md` for what each later version does. `scripts/fix_return_types.sql` must be run after v88 if v88 is ever re-installed.');
  write('README.md', t);
  console.log('updated README.md');
}

// ------------------------------------------------------------- scripts ----
{
  let t = read('scripts/README.md');
  t = t.replace('through `v98`', 'through `v102`').replace('through `v96`', 'through `v102`');
  if (!t.includes('fix_return_types.sql')) {
    t = t.replace('## One-off repairs', '`fix_return_types.sql` reinstalls report_card / report_cards / resolve_return with the enum casts; run it after v88 if v88 was ever applied last.\n\n## One-off repairs');
  }
  write('scripts/README.md', t);
  console.log('updated scripts/README.md');
}
