/**
 * The five inventory metrics, identical in the web console and the phone app.
 *
 * Source: `v_rep_stock_stats` (security_invoker view over stock_units,
 * stock_movements and users, filtered by RLS). Columns:
 *   given      -> Assigned   (cards he holds now = Remain + Scanned)
 *   remaining  -> Remain     (issued to the rep, unscanned)
 *   registered -> Scanned    (completed customer form, still his)
 *   returned   -> Returned   (returned to the office, still in outlet stock)
 *   damaged    -> Damaged    (reported damaged, not yet fixed)
 *
 * Assigned = Remain + Scanned. Returned and Damaged are separate current
 * counters: a returned card stays in Returned only while it sits in outlet
 * stock, and a damaged card stays in Damaged until it is marked fixed.
 * Never add last_issue or held here: they are technical counts.
 */
export const INVENTORY_METRICS = Object.freeze([
  {
    key: 'totalGiven',
    label: 'Assigned',
    icon: 'clipboard',
    foot: 'With reps now · Remain + Scanned',
    empty: 'No cards assigned yet.',
  },
  {
    key: 'available',
    label: 'Remain',
    icon: 'layers',
    foot: 'Unscanned cards with the reps',
    empty: 'No cards ready to scan.',
  },
  {
    key: 'scanned',
    label: 'Scanned',
    icon: 'check',
    foot: 'Registered to customers',
    empty: 'No cards scanned yet.',
  },
  {
    key: 'returned',
    label: 'Returned',
    icon: 'download',
    foot: 'Back in outlet stock',
    empty: 'Nothing returned.',
  },
  {
    key: 'damaged',
    label: 'Damaged',
    icon: 'alert',
    foot: 'Waiting to be fixed',
    empty: 'No damaged cards.',
  },
]);

export const emptyInventorySummary = () => ({
  totalGiven: 0,
  available: 0,
  scanned: 0,
  returned: 0,
  damaged: 0,
});

/** One `v_rep_stock_stats` row -> the five metrics. */
export function inventorySummaryFromRow(row = {}) {
  return {
    totalGiven: Number(row.totalGiven ?? row.given ?? 0),
    available: Number(row.available ?? row.remaining ?? 0),
    scanned: Number(row.scanned ?? row.registered ?? 0),
    returned: Number(row.returned ?? 0),
    damaged: Number(row.damaged ?? 0),
  };
}

/** Scope total for supervisors and admins; the five metrics are additive. */
export function sumInventorySummaries(rows = []) {
  return rows.reduce((total, row) => {
    const one = inventorySummaryFromRow(row);
    for (const { key } of INVENTORY_METRICS) total[key] += one[key];
    return total;
  }, emptyInventorySummary());
}

/**
 * The five cards follow the role: a sales rep sees his own cards; a counter manager
 * sees the whole outlet (every rep and himself); a supervisor the region; an admin
 * everything. The rep table below still lists each person separately.
 */
export function inventorySummaryFor(rows = [], profile = {}) {
  if (profile.role === 'sales_rep') {
    const own = rows.find((r) => r.user_id === profile.user_id);
    return { summary: inventorySummaryFromRow(own ?? {}), scope: 'Your cards' };
  }
  const scope =
    profile.role === 'team_leader'
      ? 'Your outlet'
      : profile.role === 'supervisor'
        ? 'Your region'
        : 'Across your scope';
  return { summary: sumInventorySummaries(rows), scope };
}
