/**
 * The five inventory metrics, identical in the web console and the phone app.
 *
 * Source of truth: `v_rep_stock_stats` (security_invoker view over stock_units,
 * stock_movements and users, filtered by RLS). The columns map as follows:
 *   given      -> Total Given (historical, not current stock)
 *   remaining  -> Available   (issued to the rep, unscanned)
 *   registered -> Scanned     (completed customer form)
 *   returned   -> Returned    (ever returned / taken back; no longer his)
 *   damaged    -> Damaged     (confirmed unusable)
 *
 * Total Given = Available + Scanned + Damaged + Returned (they partition every\n * card ever given).\n * Returned, damaged and scanned cards are no longer in the rep's holding, so
 * they are never part of Available. Never add last_issue or held here: they are
 * technical counts, not one of the five metrics.
 */
export const INVENTORY_METRICS = Object.freeze([
  {
    key: 'totalGiven',
    label: 'Total Given',
    history: true,
    foot: 'Cards ever assigned · history only',
    empty: 'No cards have been assigned yet.',
  },
  {
    key: 'available',
    label: 'Available',
    foot: 'Unscanned cards ready to scan',
    empty: 'No cards ready to scan.',
  },
  {
    key: 'scanned',
    label: 'Scanned',
    foot: 'Cards with a completed customer form',
    empty: 'No cards scanned yet.',
  },
  {
    key: 'returned',
    label: 'Returned',
    foot: 'Returned or taken back · no longer with him',
    empty: 'No card has been returned.',
  },
  {
    key: 'damaged',
    label: 'Damaged',
    foot: 'Confirmed unusable · view only',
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
 * The five cards follow the role: a sales rep sees his own cards; a team leader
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
