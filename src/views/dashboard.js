import { banner, card, errorText, fmtDate, fmtTime, h, icon, mount, roleName, skeletonPanel, table } from '../ui.js';
import {
  fetchOutletPool,
  fetchPendingCardRequests,
  fetchRepCounts,
  fetchRepStockStats,
  fetchScans,
  fetchStockUnassigned,
  fetchTree,
} from '../data.js';
import { inventorySummaryFromRow } from '../inventory-summary.js';

/**
 * Dashboard, by role. One screen, one job:
 *   sales rep     -> my scans and the cards I hold
 *   Counter Mgr   -> my outlet's cards, my reps, what needs a decision
 *   supervisor    -> each outlet in my region
 *   admin         -> the whole network
 * Everything here is read-only; actions lead to the page that owns them.
 */

const n = (value) => Number(value ?? 0);
const sum = (rows, pick) => rows.reduce((total, row) => total + n(pick(row)), 0);
const personName = (r) => r.full_name || r.username || 'Unnamed';
const joinMeta = (r) => [r.outlet_name, r.region_name].filter(Boolean).join(' · ');

function whenText(iso) {
  if (!iso) return '—';
  return `${fmtDate(iso)} · ${fmtTime(iso)}`;
}

/** Attention row: what, how many, and the page that fixes it. */
function attentionRow(text, count, view, go, tone = '') {
  return h(
    'div',
    { class: 'attention-row' },
    h('span', { class: 'attention-dot ' + tone }),
    h('span', { class: 'attention-text' }, text),
    h('span', { class: 'attention-count num' }, String(count)),
    h(
      'button',
      { class: 'btn secondary sm', type: 'button', onclick: () => go?.(view) },
      'Open',
    ),
  );
}

function attentionPanel(items, go) {
  return h(
    'section',
    { class: 'panel' },
    h('div', { class: 'panel-head' }, h('h2', {}, 'Needs attention')),
    items.length
      ? h('div', { class: 'attention-list' }, ...items)
      : h('p', { class: 'cell-sub attention-none' }, 'Nothing is waiting for you right now.'),
  );
}

function latestScansPanel(scans, { title = 'Latest scans', showRep = true, go } = {}) {
  return h(
    'section',
    { class: 'panel' },
    h(
      'div',
      { class: 'panel-head' },
      h('h2', {}, title),
      h(
        'button',
        { class: 'btn ghost sm', type: 'button', onclick: () => go?.('records') },
        'All records ›',
      ),
    ),
    table(
      [
        {
          label: 'Customer',
          value: (s) =>
            h(
              'div',
              {},
              h('div', { class: 'cell-strong' }, s.customer_name ?? '—'),
              h('div', { class: 'cell-sub mono' }, s.iccid ?? '—'),
            ),
        },
        { label: 'When', value: (s) => h('span', { class: 'cell-sub' }, whenText(s.created_at)) },
        ...(showRep
          ? [
              { label: 'Sales rep', value: (s) => s.sales_rep_name ?? '—' },
              { label: 'Outlet', value: (s) => h('span', { class: 'cell-sub' }, s.outlet_name ?? '—') },
            ]
          : []),
        {
          label: '',
          value: (s) => (s.card_damaged ? h('span', { class: 'pill off' }, 'damaged') : null),
        },
      ],
      scans.slice(0, 6),
      'No scans recorded yet.',
    ),
  );
}

// --------------------------------------------------------------- sales rep --
function renderRep(root, profile, { counts, stats, scans, go }) {
  const mine = counts.find((r) => r.user_id === profile.user_id) ?? { scans_today: 0, scans_total: 0 };
  const myStats = stats.find((r) => r.user_id === profile.user_id) ?? {};
  const inv = inventorySummaryFromRow(myStats);
  const myScans = scans.filter((s) => s.sales_rep_id === profile.user_id);

  const items = [];
  if (inv.returned > 0) {
    items.push(
      h(
        'div',
        { class: 'attention-row' },
        h('span', { class: 'attention-dot' }),
        h('span', { class: 'attention-text' }, 'card(s) you returned are back in outlet stock'),
        h('span', { class: 'attention-count num' }, String(inv.returned)),
      ),
    );
  }

  mount(
    root,
    h(
      'div',
      { class: 'dash-page dash-role-rep' },
      h(
        'div',
        { class: 'page-head' },
        h(
          'div',
          {},
          h('div', { class: 'crumbs' }, 'Workspace / Dashboard'),
          h('h1', {}, 'My work'),
          h('p', { class: 'sub' }, 'Your scans today, and the cards in your hand.'),
        ),
        h(
          'div',
          { class: 'page-actions' },
          h(
            'button',
            { class: 'btn', type: 'button', onclick: () => go?.('records') },
            icon('records', 16, 'ico', true),
            'Open scan records',
          ),
        ),
      ),
      h(
        'div',
        { class: 'cards dash-facts' },
        card('Scanned today', n(mine.scans_today), {
          foot: n(mine.scans_today) ? 'Keep it going' : 'No scans yet today',
        }),
        card('My scans', n(mine.scans_total), { foot: 'All time' }),
        card('Assigned', inv.totalGiven, { foot: 'Cards with you now' }),
        card('Remain', inv.available, { foot: 'Ready to scan' }),
      ),
      h(
        'div',
        { class: 'dash-grid2' },
        latestScansPanel(myScans, { title: 'My latest scans', showRep: false, go }),
        attentionPanel(
          items.length
            ? items
            : [h('p', { class: 'cell-sub attention-none' }, 'No returned cards waiting.')],
          go,
        ),
      ),
    ),
  );
}

// ------------------------------------------------------------ counter manager --
function renderLeader(root, profile, { counts, stats, pendingRequests, unassigned, pool, scans, go }) {
  const countsById = new Map(counts.map((c) => [c.user_id, c]));
  const people = stats
    .map((s) => ({
      ...inventorySummaryFromRow(s),
      user_id: s.user_id,
      full_name: s.full_name,
      username: s.username,
      role: s.role,
      outlet_name: s.outlet_name,
      scans_today: countsById.get(s.user_id)?.scans_today ?? 0,
      scans_total: countsById.get(s.user_id)?.scans_total ?? 0,
    }))
    .sort((a, b) => n(b.scans_today) - n(a.scans_today) || n(b.scans_total) - n(a.scans_total));

  const totalGiven = sum(stats, (s) => s.given);
  const totalRemain = sum(stats, (s) => s.remaining);
  const totalScanned = sum(stats, (s) => s.registered);
  const totalDamaged = sum(stats, (s) => s.damaged);
  const totalReturned = sum(stats, (s) => s.returned);
  const reps = counts.filter((r) => r.role === 'sales_rep');
  const activeReps = reps.filter((r) => r.active !== false).length;
  const scansToday = sum(reps, (r) => r.scans_today);
  const scansTotal = sum(reps, (r) => r.scans_total);

  const items = [];
  if (pendingRequests) {
    items.push(attentionRow('card request(s) waiting for your decision', pendingRequests, 'requests', go, 'hot'));
  }
  if (unassigned.length) {
    items.push(attentionRow('scan(s) of cards not linked to stock', unassigned.length, 'inventory', go));
  }
  if (totalDamaged) {
    items.push(attentionRow('damaged card(s) waiting to be fixed or left damaged', totalDamaged, 'inventory', go));
  }

  mount(
    root,
    h(
      'div',
      { class: 'dash-page dash-role-leader' },
      h(
        'div',
        { class: 'page-head' },
        h(
          'div',
          {},
          h('div', { class: 'crumbs' }, 'Workspace / Dashboard'),
          h('h1', {}, profile.outlet_name ? profile.outlet_name : 'Counter overview'),
          h('p', { class: 'sub' }, `${totalGiven} card(s) with your team · ${totalScanned} scanned · you are ${roleName(profile.role)}`),
        ),
        h(
          'div',
          { class: 'page-actions' },
          h(
            'button',
            { class: 'btn secondary', type: 'button', onclick: () => go?.('inventory') },
            'Inventory',
          ),
          h(
            'button',
            { class: 'btn', type: 'button', onclick: () => go?.('records') },
            icon('records', 16, 'ico', true),
            'Scan records',
          ),
        ),
      ),
      h(
        'div',
        { class: 'cards dash-facts' },
        card('Outlet stock', n(pool), { foot: 'Ready to assign' }),
        card('Active sales reps', activeReps, { foot: 'in your outlet' }),
        card('Assigned', totalGiven, { foot: 'With you and your reps' }),
        card('Remain', totalRemain, { foot: 'Unscanned with reps' }),
        card('Scanned', totalScanned, { foot: 'Registered to customers' }),
        card('Scans today', scansToday, { foot: scansTotal ? `${scansTotal} all time by your reps` : 'No scans yet' }),
      ),
      h(
        'div',
        { class: 'dash-grid2' },
        h(
          'section',
          { class: 'panel' },
          h(
            'div',
            { class: 'panel-head' },
            h('h2', {}, 'Your team'),
            h('span', { class: 'hint' }, 'Today first, then all time'),
          ),
          table(
            [
              {
                label: 'Person',
                value: (r) =>
                  h(
                    'div',
                    {},
                    h('span', { class: 'cell-strong' }, personName(r) + (r.user_id === profile.user_id ? ' (you)' : '')),
                    h('div', { class: 'cell-sub' }, r.role === 'team_leader' ? 'Counter manager' : 'Sales rep'),
                  ),
              },
              { label: 'Today', value: (r) => h('span', { class: 'num big' }, String(n(r.scans_today))) },
              { label: 'Total', value: (r) => h('span', { class: 'num' }, String(n(r.scans_total))) },
              { label: 'Assigned', value: (r) => h('span', { class: 'num' }, String(r.totalGiven)) },
              { label: 'Remain', value: (r) => h('span', { class: 'num' }, String(r.available)) },
              { label: 'Scanned', value: (r) => h('span', { class: 'num' }, String(r.scanned)) },
            ],
            people,
            'No one holds cards in this outlet yet.',
          ),
        ),
        attentionPanel(items, go),
      ),
      latestScansPanel(scans, { go }),
    ),
  );
}

// ---------------------------------------------------------------- supervisor / admin --
function renderOverview(root, profile, { counts, stats, tree, pendingRequests, unassigned, pool, scans, go, isAdmin }) {
  const isSupervisor = profile.role === 'supervisor';
  const reps = counts.filter((r) => r.role === 'sales_rep');
  const activeReps = reps.filter((r) => r.active !== false).length;
  const scansToday = sum(reps, (r) => r.scans_today);
  const scansTotal = sum(reps, (r) => r.scans_total);
  const totalDamaged = sum(stats, (s) => s.damaged);
  const totalGiven = sum(stats, (s) => s.given);
  const totalScanned = sum(stats, (s) => s.registered);

  const outletNames = new Set();
  (tree.outlets ?? []).forEach((o) => { if (o.name) outletNames.add(o.name); });
  stats.forEach((s) => { if (s.outlet_name) outletNames.add(s.outlet_name); });
  counts.forEach((c) => { if (c.outlet_name) outletNames.add(c.outlet_name); });

  const outletRows = [...outletNames]
    .map((name) => {
      const st = stats.filter((s) => s.outlet_name === name);
      const co = counts.filter((c) => c.outlet_name === name);
      const coReps = co.filter((c) => c.role === 'sales_rep' && c.active !== false);
      return {
        name,
        reps: coReps.length,
        today: sum(coReps, (c) => c.scans_today),
        total: sum(coReps, (c) => c.scans_total),
        assigned: sum(st, (s) => s.given),
        remain: sum(st, (s) => s.remaining),
        scanned: sum(st, (s) => s.registered),
        damaged: sum(st, (s) => s.damaged),
      };
    })
    .filter((r) => r.reps > 0 || r.assigned > 0 || r.total > 0 || r.today > 0)
    .sort((a, b) => b.today - a.today || b.total - a.total || a.name.localeCompare(b.name));

  const scopeRows = tree.outlets ?? [];
  const items = [];
  if (pendingRequests) {
    items.push(attentionRow('card request(s) waiting for review', pendingRequests, 'requests', go, 'hot'));
  }
  if (unassigned.length) {
    items.push(attentionRow('scan(s) of cards not linked to stock', unassigned.length, 'inventory', go));
  }
  if (totalDamaged) {
    items.push(attentionRow('damaged card(s) waiting to be fixed or left damaged', totalDamaged, 'inventory', go));
  }

  const place = isAdmin ? 'network' : (profile.region_name || 'region');
  const title = isAdmin ? 'Network overview' : 'Region overview';

  const topCards = [
    card('Scans today', scansToday, { foot: `Across ${isAdmin ? 'all outlets' : 'your region'}` }),
    card('Scans total', scansTotal, { foot: 'All time by sales reps' }),
    card('Active sales reps', activeReps, { foot: `${reps.length} in ${isAdmin ? 'network' : 'region'}` }),
    card('Outlets', scopeRows.length || outletRows.length, { foot: isAdmin ? 'All outlets' : 'In your region' }),
  ];
  if (!isAdmin) topCards.push(card('Outlet stock', n(pool), { foot: 'Ready to assign in region' }));

  mount(
    root,
    h(
      'div',
      { class: 'dash-page dash-role-' + profile.role },
      h(
        'div',
        { class: 'page-head' },
        h(
          'div',
          {},
          h('div', { class: 'crumbs' }, 'Workspace / Dashboard'),
          h('h1', {}, title),
          h('p', { class: 'sub' }, `${isAdmin ? 'Every outlet' : profile.region_name || 'Your region'} · ${totalGiven} card(s) assigned · ${totalScanned} scanned`),
        ),
        h(
          'div',
          { class: 'page-actions' },
          h(
            'button',
            { class: 'btn secondary', type: 'button', onclick: () => go?.('inventory') },
            'Inventory',
          ),
          h(
            'button',
            { class: 'btn', type: 'button', onclick: () => go?.('records') },
            icon('records', 16, 'ico', true),
            'Scan records',
          ),
        ),
      ),
      h('div', { class: 'cards dash-facts' }, ...topCards),
      h(
        'div',
        { class: 'dash-grid2' },
        h(
          'section',
          { class: 'panel' },
          h(
            'div',
            { class: 'panel-head' },
            h('h2', {}, 'By outlet'),
            h('span', { class: 'hint' }, 'Today first, then all time'),
          ),
          table(
            [
              { label: 'Outlet', value: (r) => h('span', { class: 'cell-strong' }, r.name) },
              { label: 'Reps', value: (r) => h('span', { class: 'num' }, String(r.reps)) },
              { label: 'Today', value: (r) => h('span', { class: 'num big' }, String(r.today)) },
              { label: 'Total', value: (r) => h('span', { class: 'num' }, String(r.total)) },
              { label: 'Assigned', value: (r) => h('span', { class: 'num' }, String(r.assigned)) },
              { label: 'Remain', value: (r) => h('span', { class: 'num' }, String(r.remain)) },
              { label: 'Scanned', value: (r) => h('span', { class: 'num' }, String(r.scanned)) },
            ],
            outletRows,
            'No outlets with activity yet.',
          ),
        ),
        attentionPanel(items, go),
      ),
      latestScansPanel(scans, { go }),
    ),
  );
}

// -------------------------------------------------------------------- entry --
export async function renderDashboard(root, { profile, go }) {
  mount(root, h('div', {}, skeletonPanel(4), skeletonPanel(3)));

  try {
    const role = profile.role;
    const needsPool = role === 'team_leader' || role === 'supervisor';
    const [counts, stats, tree, pendingRequests, unassigned, pool, scans] = await Promise.all([
      fetchRepCounts().catch(() => []),
      fetchRepStockStats().catch(() => []),
      role === 'admin' || role === 'supervisor'
        ? fetchTree().catch(() => ({ zones: [], regions: [], outlets: [] }))
        : Promise.resolve({ zones: [], regions: [], outlets: [] }),
      role === 'admin' || role === 'team_leader'
        ? fetchPendingCardRequests().catch(() => 0)
        : Promise.resolve(0),
      role === 'sales_rep' ? Promise.resolve([]) : fetchStockUnassigned().catch(() => []),
      needsPool ? fetchOutletPool().catch(() => 0) : Promise.resolve(0),
      fetchScans(8).catch(() => []),
    ]);

    if (role === 'sales_rep') {
      renderRep(root, profile, { counts, stats, scans, go });
    } else if (role === 'team_leader') {
      renderLeader(root, profile, { counts, stats, pendingRequests: n(pendingRequests), unassigned, pool, scans, go });
    } else {
      renderOverview(root, profile, {
        counts, stats, tree, pendingRequests: n(pendingRequests), unassigned, pool, scans, go, isAdmin: role === 'admin',
      });
    }
  } catch (error) {
    mount(
      root,
      h(
        'div',
        { class: 'panel' },
        h('h1', {}, 'Dashboard'),
        banner('error', errorText(error)),
      ),
    );
  }
}
