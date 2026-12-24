import { banner, card, h, icon, mount, pill, roleName, rolePill, skeletonPanel, table, errorText } from '../ui.js';
import { assignPanel, openAssignDialog } from './inventory-assign.js';
import { identifierPicker } from './identifier-picker.js';
import { outletStockPanel } from './outlet-stock.js';
import { requestsPanel } from './inventory-requests.js';
import { deriveIccid, isIccid, isImsi } from '../iccid.js';
import { INVENTORY_METRICS, inventorySummaryFor, inventorySummaryFromRow } from '../inventory-summary.js';
import { historyPanel, writeOffPanel } from './inventory-tools.js';
import {
  adoptScan,
  leaderAddToStock,
  dismissScan,
  fetchRegionStock,
  fetchStockAssignments,
  fetchStockByOutlet,
  fetchOutletPool,
  fetchStockByRep,
  fetchStockUnassigned,
  fetchReturnedCards,
  fetchPendingCardRequests,
  fetchUsers,
  issueStock,
  movePoolCard,
  issueStockByIdentifiers,
  deleteStockBatch,
  fetchBatchUnitsAll,
  fetchWrittenOff,
  restoreStock,
  resolveReturnedCard,
  fetchBatches,
  fetchRepStockStats,
  linkScansToStock,
  pairStockUnits,
  receiveStock,
  receiveStockList,
} from '../data.js';
import { useRealtime, getCached, setCached, invalidateCache } from '../realtime.js';

const REALTIME_TTL_MS = 60_000; // 60 seconds cache

const num = (v) => (v === undefined || v === null ? '—' : String(v));

/** Tab strip reused from the other reports. */
/** Batch names read as words: Batch-2026-12-09-09-52-57 (local time). */
function batchCode(when = new Date()) {
  const pad = (n) => String(n).padStart(2, '0');
  const date = `${when.getFullYear()}-${pad(when.getMonth() + 1)}-${pad(when.getDate())}`;
  const time = `${pad(when.getHours())}-${pad(when.getMinutes())}-${pad(when.getSeconds())}`;
  return `Batch-${date}-${time}`;
}
function tabs(items, active, onPick) {
  return h(
    'div',
    { class: 'segment', style: { margin: '0 0 16px' } },
    ...items.map(([value, label]) =>
      h(
        'button',
        {
          type: 'button',
          class: `seg${active === value ? ' active' : ''}`,
          onclick: () => onPick(value),
        },
        label,
      ),
    ),
  );
}

/**
 * SIM-card inventory.
 *
 * Balance is the number that matters: how many cards a rep holds and how many are
 * still unregistered. Issuing happens here (website only); the app only registers.
 */
export async function renderInventory(root, { profile }) {
  mount(root, h('div', {}, skeletonPanel(6)));

  const isAdmin = profile.role === 'admin';
  const canIssue = ['admin', 'supervisor', 'team_leader'].includes(profile.role);
  const canResolveReturns = canIssue;
  const canRequest = profile.role === 'team_leader';
  // Requests are paused: a team leader receives stock himself for now. Flip this
  // back to true to restore the approve-before-stock workflow.
  const STOCK_REQUESTS_ENABLED = false;

  let tab = 'assign';
  let reps = [];
  let outlets = [];
  let unassigned = [];
  let assignments = [];
  let writtenOff = [];
  let users = [];
  let stockStats = [];
  let loadError = null;

  const bodySlot = h('div', {});
  const cardsSlot = h('div', { class: 'cards inventory-summary' });
  const statusSlot = h('div', {});

  /** Fail fast: a request that never settles used to leave the page blank. */
  const withDeadline = (label, promise, ms = 12000) =>
    Promise.race([
      promise,
      new Promise((_, reject) =>
        window.setTimeout(() => reject(new Error(`${label} did not answer within ${ms / 1000}s`)), ms),
      ),
    ]);

  let lastUpdated = new Date();
  let refreshScheduled = false;

  async function load() {
    statusSlot.replaceChildren();
    loadError = null;
    const started = Date.now();
    try {
      // Use cached values immediately, then fetch from server
      const cachedReps = getCached('inventory_reps');
      const cachedOutlets = getCached('inventory_outlets');
      const cachedUnassigned = getCached('inventory_unassigned');
      const cachedAssignments = getCached('inventory_assignments');
      const cachedWrittenOff = getCached('inventory_written_off');
      const cachedUsers = getCached('inventory_users');
      const cachedStockStats = getCached('inventory_stock_stats');

      // Start server fetches in background
      const serverPromise = Promise.all([
        withDeadline('stock by rep', fetchStockByRep()).catch(() => []),
        withDeadline('stock by outlet', fetchStockByOutlet()).catch(() => []),
        withDeadline('reconciliation', fetchStockUnassigned()).catch(() => []),
        withDeadline('assignments', fetchStockAssignments()).catch(() => []),
        withDeadline('written off', fetchWrittenOff()).catch(() => []),
        withDeadline('users', fetchUsers()).catch(() => []),
        withDeadline('inventory summary', fetchRepStockStats()).catch(() => []),
      ]);

      [reps, outlets, unassigned, assignments, writtenOff, users, stockStats] = await serverPromise;

      // Cache the freshly fetched data
      setCached('inventory_reps', reps);
      setCached('inventory_outlets', outlets);
      setCached('inventory_unassigned', unassigned);
      setCached('inventory_assignments', assignments);
      setCached('inventory_written_off', writtenOff);
      setCached('inventory_users', users);
      setCached('inventory_stock_stats', stockStats);

      lastUpdated = new Date();
    } catch (error) {
      loadError = error;
      statusSlot.replaceChildren(banner('error', errorText(error)));
      // Fall back to cached data if available
      if (cachedReps) reps = cachedReps;
      if (cachedOutlets) outlets = cachedOutlets;
      if (cachedUnassigned) unassigned = cachedUnassigned;
      if (cachedAssignments) assignments = cachedAssignments;
      if (cachedWrittenOff) writtenOff = cachedWrittenOff;
      if (cachedUsers) users = cachedUsers;
      if (cachedStockStats) stockStats = cachedStockStats;
      statusSlot.replaceChildren(banner('error', errorText(error)));
    } finally {
      // A quiet note when the data arrives late, so "empty" is never a mystery.
      if (Date.now() - started > 4000 && !loadError) {
        statusSlot.replaceChildren(
          banner('ok', `Loaded in ${Math.round((Date.now() - started) / 1000)}s — the queries are slow.`),
        );
      }
    }
  }

  /** Re-render the "Last updated" timestamp in the page head. */
  function rerenderTimestamp() {
    const timestampEl = root?.querySelector?.('.page-head-actions .muted');
    if (timestampEl) {
      timestampEl.textContent = lastUpdated.toLocaleTimeString();
    }
  };

  /** Re-reads only the numbers that change after an action. */
  async function refreshLive() {
    const [r, u, a, w, s] = await Promise.all([
      fetchStockByRep().catch(() => reps),
      fetchStockUnassigned().catch(() => unassigned),
      fetchStockAssignments().catch(() => assignments),
      fetchWrittenOff().catch(() => writtenOff),
      fetchRepStockStats().catch(() => stockStats),
    ]);
    reps = r;
    unassigned = u;
    assignments = a;
    writtenOff = w;
    stockStats = s;
    // Refresh cache so realtime subscribers also get the new values
    setCached('inventory_reps', reps);
    setCached('inventory_stock_stats', stockStats);
    drawCards();
    await loadOutletPool();
    await draw();
  }

  /** Set up realtime subscriptions for live inventory updates.
   *  Subscribes to stock_units, scans, card_requests, and stock_movements.
   *  Updates UI incrementally when changes occur.
   *  Returns a cleanup function to unsubscribe when the view unmounts.
   */
  function setupRealtime() {
    // Cache fetches for faster tab navigation
    const unsubscribeStockUnits = useRealtime({
      onStockUnits: (rows) => {
        // stock_units changes affect the rep's holding counts
        fetchStockByRep().then((rows) => {
          setCached('inventory_reps', rows);
          drawCards();
        });
      },
    }).cleanup;

    const unsubscribeScans = useRealtime({
      onScans: (rows) => {
        // scans changes affect the dashboard and assigned counts
        fetchRepStockStats().then((rows) => {
          setCached('inventory_stock_stats', rows);
          drawCards();
        });
      },
    }).cleanup;

    const unsubscribeCardRequests = useRealtime({
      onCardRequests: (rows) => {
        // card_requests changes affect the requests panel
        fetchPendingCardRequests().then((count) => {
          // update badge visible in dashboard
          if (window.__ICC_REQ_Badge) {
            window.__ICC_REQ_Badge.textContent = String(count ?? 0);
          }
        });
      },
    }).cleanup;

    const unsubscribeStockMovements = useRealtime({
      onStockMovements: (rows) => {
        // stock_movements changes affect written off / returned views
        fetchWrittenOff().then((rows) => {
          setCached('inventory_written_off', rows);
          drawnWrittenOffView();
        });
      },
    }).cleanup;

    // Schedule automatic fallback refresh every 60 seconds
    if (!refreshScheduled) {
      refreshScheduled = true;
      setInterval(async () => {
        // Only refresh if no tab interaction is happening
        try { await refreshLive(); } catch (_) {}
      }, REALTIME_TTL_MS);
    }

    // Return cleanup function
    return () => {
      unsubscribeStockUnits();
      unsubscribeScans();
      unsubscribeCardRequests();
      unsubscribeStockMovements();
      refreshScheduled = false;
      // Clear cache when view unmounts
      invalidateCache('inventory_reps');
      invalidateCache('inventory_outlets');
      invalidateCache('inventory_unassigned');
      invalidateCache('inventory_assignments');
      invalidateCache('inventory_written_off');
      invalidateCache('inventory_users');
      invalidateCache('inventory_stock_stats');
    };
  }

  let outletPool = 0;

  async function loadOutletPool() {
    if (profile.role !== 'team_leader' && profile.role !== 'supervisor') return;
    try {
      outletPool = await fetchOutletPool();
      drawCards();
    } catch (_) {
      // Leave the card at its last value.
    }
  }

  function drawCards() {
    // The same five metrics as the dashboard and the phone app, from v_rep_stock_stats.
    const { summary, scope } = inventorySummaryFor(stockStats, profile);
    cardsSlot.replaceChildren(
      ...INVENTORY_METRICS.map((metric) =>
        card(metric.label, summary[metric.key], {
          accent: metric.history ? 'history' : '',
          foot: summary[metric.key] ? `${metric.foot} · ${scope}` : metric.empty,
        }),
      ),
    );
  }

  function balancesView() {
    const statsById = new Map(stockStats.map((r) => [r.user_id, r]));
    const rows = reps.map((r) => ({
      ...r,
      ...inventorySummaryFromRow(statsById.get(r.user_id) ?? {}),
    }));

    return table(
      [
        {
          label: 'Person',
          value: (r) =>
            h(
              'span',
              { class: 'cell-strong' },
              (r.full_name || r.username) + (r.user_id === profile.user_id ? ' (you)' : ''),
            ),
        },
        { label: 'Role', value: (r) => rolePill(r.role) },
        { label: 'Outlet', value: (r) => r.outlet_name ?? '—' },
        { label: 'Region', value: (r) => r.region_name ?? '—' },
        { label: 'Total Given', value: (r) => num(r.totalGiven) },
        {
          label: 'Available',
          value: (r) =>
            h(
              'span',
              {
                class: 'cell-strong',
                style: { color: Number(r.available ?? 0) > 0 ? 'var(--ink)' : 'var(--muted)' },
              },
              num(r.available),
            ),
        },
        { label: 'Scanned', value: (r) => num(r.scanned) },
        { label: 'Returned', value: (r) => num(r.returned) },
        { label: 'Damaged', value: (r) => num(r.damaged) },
        canIssue
          ? {
              label: 'Assign',
              value: (r) => {
                if (r.user_id === profile.user_id) return h('span', { class: 'hint' }, 'you');
                if (r.role !== 'sales_rep') return h('span', { class: 'hint' }, '—');

                const qty = h('input', {
                  type: 'number',
                  min: '1',
                  step: '1',
                  value: '10',
                  style: { width: '68px', height: '32px', padding: '0 6px' },
                });
                const feedback = h('span', { class: 'hint' });
                const button = h(
                  'button',
                  {
                    class: 'btn secondary sm',
                    type: 'button',
                    onclick: async () => {
                      const n = Number(qty.value);
                      if (!Number.isFinite(n) || n < 1) {
                        feedback.textContent = 'qty?';
                        return;
                      }
                      button.disabled = true;
                      try {
                        const issued = await issueStock(r.user_id, n, null);
                        feedback.textContent = '+' + issued;
                        await load();
                        drawCards();
                      } catch (error) {
                        feedback.textContent = error.message;
                      } finally {
                        button.disabled = false;
                      }
                    },
                  },
                  'Give',
                );

                return h(
                  'div',
                  { style: { display: 'flex', gap: '6px', alignItems: 'center' } },
                  qty,
                  button,
                  feedback,
                );
              },
            }
          : null,
      ].filter(Boolean),
      rows,
      'No cards assigned yet. Receive a delivery, then assign them to a rep.',
    );
  }

  function writtenOffView() {
    const rows = writtenOff.map((r) => ({
      ...r,
      status: r.to_status,
    }));

    return table(
      [
        { label: 'When', value: (r) => new Date(r.created_at).toLocaleString() },
        { label: 'ICCID', value: (r) => h('span', { class: 'mono' }, r.iccid ?? '—') },
        { label: 'IMSI', value: (r) => h('span', { class: 'mono' }, r.imsi ?? '—') },
        {
          label: 'Outcome',
          value: (r) =>
            pill(r.status === 'damaged' ? 'damaged' : 'returned', r.status === 'damaged' ? 'off' : 'neutral'),
        },
        { label: 'Reason', value: (r) => r.reason ?? '—' },
        { label: 'By', value: (r) => r.actor_name ?? '—' },
        {
          label: '',
          value: (r) => {
            if (r.status === 'returned') {
              return canResolveReturns
                ? h(
                    'button',
                    {
                      class: 'btn ghost sm',
                      type: 'button',
                      onclick: () => {
                        tab = 'returnedCards';
                        renderTabs();
                        draw();
                      },
                    },
                    'Open Returned Cards',
                  )
                : h('span', { class: 'hint' }, 'Quarantined');
            }
            return h(
              'button',
              {
                class: 'btn ghost sm',
                type: 'button',
                onclick: async (event) => {
                  const button = event.currentTarget;
                  if (!window.confirm('Put this card back into stock?')) return;
                  button.disabled = true;
                  try {
                    await restoreStock(r.iccid ?? r.imsi);
                    await refreshLive();
                    statusSlot.replaceChildren(
                      banner('ok', `${r.iccid ?? r.imsi} is back in stock.`),
                    );
                  } catch (error) {
                    button.disabled = false;
                    statusSlot.replaceChildren(banner('error', errorText(error)));
                  }
                },
              },
              'Back to stock',
            );
          },
        },
      ],
      rows,
      'Nothing damaged or returned yet.',
    );
  }

  /**
   * Returns: cards a rep handed back. Tick several and resolve them together —
   * "Return to stock" puts each card straight into its original outlet's stock.
   */
  function returnedCardsView() {
    const slot = h('div', {}, h('p', { class: 'sub' }, 'Loading returned cards…'));
    const status = h('div', { style: { marginBottom: '12px' } });
    const count = h('div', { class: 'hint', style: { marginBottom: '10px' } });
    const selected = new Set();
    let rowsNow = [];
    let toolbar = null;
    let headerBox = null;

    const keyOf = (r) => r.iccid || r.imsi || '';

    const paintToolbar = () => {
      if (!toolbar) return;
      const n = selected.size;
      toolbar.replaceChildren(
        h('span', { class: 'hint' }, `${n} selected of ${rowsNow.length}`),
        h(
          'button',
          {
            class: 'btn sm',
            type: 'button',
            disabled: !n || !canResolveReturns,
            onclick: (event) => bulk('fixed', event.currentTarget),
          },
          'Return selected to stock',
        ),
        h(
          'button',
          {
            class: 'btn ghost sm',
            type: 'button',
            disabled: !n || !canResolveReturns,
            onclick: (event) => bulk('unfixable', event.currentTarget),
          },
          'Mark selected damaged',
        ),
        h(
          'button',
          {
            class: 'btn ghost sm',
            type: 'button',
            disabled: !n,
            onclick: () => {
              selected.clear();
              if (headerBox) headerBox.checked = false;
              refreshBoxes();
              paintToolbar();
            },
          },
          'Clear selection',
        ),
      );
    };

    let refreshBoxes = () => {};

    const bulk = async (outcome, button) => {
      const ids = [...selected].filter(Boolean);
      if (!ids.length) return;
      const verb =
        outcome === 'fixed'
          ? `Return ${ids.length} card(s) to their outlet stock?`
          : `Mark ${ids.length} card(s) as damaged? They cannot be used again.`;
      if (!window.confirm(verb)) return;

      button.disabled = true;
      let done = 0;
      const failed = [];
      const reasonText =
        outcome === 'fixed' ? 'Checked and returned to stock' : 'Damaged on inspection';
      for (const identifier of ids) {
        try {
          await resolveReturnedCard(identifier, outcome, reasonText);
          done += 1;
          selected.delete(identifier);
        } catch (error) {
          failed.push(identifier);
        }
      }

      status.replaceChildren(
        banner(
          failed.length ? 'error' : 'ok',
          outcome === 'fixed'
            ? `${done} card(s) back in the outlet stock${failed.length ? ' · failed: ' + failed.join(', ') : ''}`
            : `${done} card(s) marked damaged${failed.length ? ' · failed: ' + failed.join(', ') : ''}`,
        ),
      );
      await loadReturns();
      await refreshLive();
    };

    const act = async (r, outcome, button) => {
      const identifier = keyOf(r);
      if (!identifier) return;
      const outlet = r.outlet_name ? `the ${r.outlet_name} outlet stock` : 'outlet stock';
      const question =
        outcome === 'fixed'
          ? `Return ${identifier} to ${outlet}?`
          : `Mark ${identifier} as damaged? It cannot be used again.`;
      if (!window.confirm(question)) return;
      button.disabled = true;
      try {
        await resolveReturnedCard(
          identifier,
          outcome,
          outcome === 'fixed' ? 'Checked and returned to stock' : 'Damaged on inspection',
        );
        status.replaceChildren(
          banner(
            'ok',
            outcome === 'fixed'
              ? `${identifier} is back in ${outlet}.`
              : `${identifier} is marked damaged.`,
          ),
        );
        selected.delete(identifier);
        await loadReturns();
        await refreshLive();
      } catch (error) {
        button.disabled = false;
        status.replaceChildren(banner('error', errorText(error)));
      }
    };

    const loadReturns = () => {
      return fetchReturnedCards(300)
        .then((rows) => {
          rowsNow = rows;
          // drop ticks for cards that are no longer waiting
          for (const key of [...selected]) {
            if (!rows.some((r) => keyOf(r) === key)) selected.delete(key);
          }

          count.textContent = rows.length
            ? `${rows.length} returned card(s) waiting for a decision`
            : '';

          headerBox = canResolveReturns
            ? h('input', {
                type: 'checkbox',
                'aria-label': 'Select all',
                title: 'Select all',
                checked: rows.length > 0 && selected.size === rows.length,
                onchange: (event) => {
                  if (event.target.checked) {
                    rows.forEach((r) => selected.add(keyOf(r)));
                  } else {
                    selected.clear();
                  }
                  rows.forEach((r) => {
                    const box = document.querySelector(`input[data-ret="${CSS.escape(keyOf(r))}"]`);
                    if (box) box.checked = event.target.checked;
                  });
                  paintToolbar();
                },
              })
            : '';

          toolbar = canResolveReturns ? h('div', { class: 'returns-toolbar' }) : null;
          toolbarSlot.replaceChildren(toolbar ?? '');

          const columns = [];
          if (canResolveReturns) {
            columns.push({ label: headerBox, value: () => '' });
          }
          columns.push(
            {
              label: 'Returned',
              value: (r) =>
                r.returned_at ? new Date(r.returned_at).toLocaleString() : '—',
            },
            { label: 'ICCID', value: (r) => h('span', { class: 'mono cell-strong' }, r.iccid ?? '—') },
            { label: 'IMSI', value: (r) => h('span', { class: 'mono' }, r.imsi ?? '—') },
            {
              label: 'Returned from',
              value: (r) =>
                r.rep_name
                  ? h('span', { class: 'cell-strong' }, r.rep_name)
                  : h('span', { class: 'hint' }, 'Outlet stock'),
            },
            {
              label: 'Handled by',
              value: (r) =>
                r.actor_name && r.actor_name !== r.rep_name ? r.actor_name : '—',
            },
            { label: 'Outlet', value: (r) => r.outlet_name ?? '—' },
            { label: 'Why', value: (r) => r.reason ?? '—' },
            {
              label: 'Scan',
              value: (r) =>
                pill(r.scanned ? 'scanned' : 'not scanned', r.scanned ? 'neutral' : 'off'),
            },
            {
              label: 'Action',
              value: (r) => {
                const identifier = keyOf(r);
                if (!identifier) return h('span', { class: 'hint' }, 'No identifier');
                if (!canResolveReturns) {
                  return h('span', { class: 'hint' }, 'Waiting for a leader');
                }
                return h(
                  'div',
                  { class: 'row-actions' },
                  h(
                    'button',
                    {
                      class: 'btn sm',
                      type: 'button',
                      onclick: (event) => act(r, 'fixed', event.currentTarget),
                    },
                    'Return to stock',
                  ),
                  h(
                    'button',
                    {
                      class: 'btn ghost sm',
                      type: 'button',
                      onclick: (event) => act(r, 'unfixable', event.currentTarget),
                    },
                    'Mark damaged',
                  ),
                );
              },
            },
          );

          // The tick column: rebuild the value per row after the table is made.
          if (canResolveReturns) {
            columns[0] = {
              label: headerBox,
              value: (r) => {
                const identifier = keyOf(r);
                return h('input', {
                  type: 'checkbox',
                  dataset: { ret: identifier },
                  'aria-label': `Select ${identifier}`,
                  checked: selected.has(identifier),
                  onchange: (event) => {
                    if (event.target.checked) {
                      selected.add(identifier);
                    } else {
                      selected.delete(identifier);
                    }
                    if (headerBox) {
                      headerBox.checked =
                        rowsNow.length > 0 && selected.size === rowsNow.length;
                    }
                    paintToolbar();
                  },
                });
              },
            };
          }

          refreshBoxes = () => {
            rowsNow.forEach((r) => {
              const box = slot.querySelector(`input[data-ret="${CSS.escape(keyOf(r))}"]`);
              if (box) box.checked = selected.has(keyOf(r));
            });
            if (headerBox) {
              headerBox.checked = rowsNow.length > 0 && selected.size === rowsNow.length;
            }
          };

          slot.replaceChildren(table(columns, rows, 'No returned cards are waiting.'));
          paintToolbar();
        })
        .catch((error) => slot.replaceChildren(banner('error', errorText(error))));
    };

    const toolbarSlot = h('div', {});
    loadReturns();
    return h('div', {}, status, count, toolbarSlot, slot);
  }

  function assignmentsView() {
    return table(
      [
        { label: 'When', value: (r) => new Date(r.created_at).toLocaleString() },
        { label: 'Team leader', value: (r) => r.team_leader_name ?? '—' },
        { label: 'Employee', value: (r) => h('span', { class: 'cell-strong' }, r.employee_name ?? '—') },
        { label: 'ICCID', value: (r) => r.iccid ?? '—' },
        { label: 'IMSI', value: (r) => r.imsi ?? '—' },
        { label: 'Qty', value: (r) => String(r.quantity ?? 1) },
      ],
      assignments,
      'No assignments yet. Give cards to a rep from the Rep balances tab.',
    );
  }
  function outletsView() {
    return table(
      [
        { label: 'Outlet', value: (r) => h('span', { class: 'cell-strong' }, r.outlet_name) },
        { label: 'Region', value: (r) => r.region_name ?? '—' },
        { label: 'In stock', value: (r) => num(r.in_stock) },
        { label: 'Issued', value: (r) => num(r.issued) },
        { label: 'Registered', value: (r) => num(r.registered) },
        { label: 'Written off', value: (r) => num(r.written_off) },
      ],
      outlets,
      'No outlets in your scope.',
    );
  }

  function unassignedView() {
    const selected = new Set();
    const selectAll = h('input', { type: 'checkbox', 'aria-label': 'Select all cards' });
    const bulk = h('button', { class: 'btn primary sm', type: 'button', disabled: true }, 'Add selected to stock');
    const toolbar = h('div', { class: 'toolbar', style: { justifyContent: 'space-between', marginBottom: '10px' } },
      h('label', { class: 'filter' }, selectAll, h('span', {}, 'Select all')),
      bulk,
    );
    const update = () => { bulk.disabled = selected.size === 0; };
    selectAll.addEventListener('change', () => {
      unassigned.forEach((r) => selectAll.checked ? selected.add(r.iccid) : selected.delete(r.iccid));
      root.querySelectorAll('input[data-card-select]').forEach((box) => { box.checked = selectAll.checked; });
      update();
    });
    bulk.addEventListener('click', async () => {
      const ids = [...selected];
      if (!ids.length || !window.confirm(`Add ${ids.length} card(s) to stock?`)) return;
      bulk.disabled = true;
      try { await Promise.all(ids.map((id) => adoptScan(id))); statusSlot.replaceChildren(banner('ok', `${ids.length} card(s) added to stock.`)); await refreshLive(); }
      catch (error) { bulk.disabled = false; statusSlot.replaceChildren(banner('error', errorText(error))); }
    });
    const root = h('div', {}, toolbar);
    root.append(table(
      [
        { label: '', value: (r) => h('input', { type: 'checkbox', 'data-card-select': 'true', 'aria-label': `Select ${r.iccid}`, onchange: (e) => { e.target.checked ? selected.add(r.iccid) : selected.delete(r.iccid); selectAll.checked = unassigned.length > 0 && selected.size === unassigned.length; update(); } }) },
        { label: 'ICCID', value: (r) => h('span', { class: 'cell-strong' }, r.iccid) },
        { label: 'Scanned by', value: (r) => r.sales_rep_name ?? '—' },
        { label: 'Card status', value: (r) => r.unit_status ?? 'never issued' },
        {
          label: 'When',
          value: (r) => (r.created_at ? new Date(r.created_at).toLocaleString() : '—'),
        },
        {
          label: 'Resolve',
          value: (r) =>
            h(
              'div',
              { class: 'row-actions' },
              h(
                'button',
                {
                  class: 'btn secondary sm',
                  type: 'button',
                  onclick: async (event) => {
                    const button = event.currentTarget;
                    if (
                      !window.confirm(
                        'Add ' +
                          r.iccid +
                          ' to stock, give it to ' +
                          (r.sales_rep_name ?? 'the rep') +
                          ' and register it?',
                      )
                    ) {
                      return;
                    }
                    button.disabled = true;
                    try {
                      const out = await adoptScan(r.iccid);
                      statusSlot.replaceChildren(
                        banner(
                          'ok',
                          out.adopted
                            ? r.iccid + ' added to stock and registered to ' + out.rep
                            : r.iccid + ' was already his card',
                        ),
                      );
                      await refreshLive();
                    } catch (error) {
                      button.disabled = false;
                      statusSlot.replaceChildren(banner('error', errorText(error)));
                    }
                  },
                },
                'Add to stock',
              ),
              h(
                'button',
                {
                  class: 'btn ghost sm',
                  type: 'button',
                  onclick: async (event) => {
                    const why = window.prompt('Why is it not ours? (test, typo, duplicate…)');
                    if (why === null) return;
                    if (!why.trim()) return;
                    const button = event.currentTarget;
                    button.disabled = true;
                    try {
                      await dismissScan(r.scan_id, why.trim());
                      statusSlot.replaceChildren(
                        banner('ok', r.iccid + ' marked not ours — kept in the history'),
                      );
                      await refreshLive();
                    } catch (error) {
                      button.disabled = false;
                      statusSlot.replaceChildren(banner('error', errorText(error)));
                    }
                  },
                },
                'Not our card',
              ),
            ),
        },
      ],
      unassigned,
      'Nothing to reconcile — every scanned card was issued to the rep who scanned it.',
    ));
    return root;
  }

  function issueView() {
    // Only people this caller may issue to, so the list cannot lead to a refusal.
    const candidates = users.filter((u) => {
      if (!u.active) return false;
      if (profile.role === 'admin' || profile.role === 'supervisor') {
        return u.role === 'sales_rep' || u.role === 'team_leader';
      }
      return u.role === 'sales_rep' && u.team_leader_id === profile.user_id;
    });

    const person = h(
      'select',
      {},
      h('option', { value: '' }, 'Choose a person…'),
      ...candidates.map((u) =>
        h(
          'option',
          { value: u.id },
          `${u.full_name || u.username} · ${u.role === 'sales_rep' ? 'rep' : 'team leader'}`,
        ),
      ),
    );

    // The first nine digits are the same on every card, so they are typed once
    // here and a line only needs the rest.
    const prefix = h('input', {
      type: 'text',
      value: '892526379',
      inputmode: 'numeric',
      style: { maxWidth: '200px', fontFamily: 'ui-monospace, Menlo, Consolas, monospace' },
    });

    const text = h('textarea', {
      rows: '8',
      placeholder: 'Only the rest of each ICCID, e.g.\n90000001234\n90000001235\n\nA full ICCID or an IMSI works too.',
      style: { fontFamily: 'ui-monospace, Menlo, Consolas, monospace' },
    });
    const reason = h('input', { type: 'text', placeholder: 'optional' });
    const submit = h('button', { class: 'btn', type: 'submit' }, 'Issue these cards');
    const result = h('div', {});
    const preview = h('div', { class: 'hint', style: { marginTop: '6px' } }, 'Nothing entered yet.');

    const entries = () => {
      const head = prefix.value.replace(/\D/g, '');
      return text.value
        .split(/[\s,;]+/)
        .map((v) => v.replace(/\D/g, ''))
        .filter(Boolean)
        .map((digits) => (digits.length === 20 ? digits : head + digits));
    };

    const updatePreview = () => {
      const ids = entries();
      const unique = new Set(ids);
      preview.textContent = ids.length
        ? `${ids.length} identifier(s) · e.g. ${ids[0]}${ids.length !== unique.size ? ` · ${ids.length - unique.size} duplicate(s) ignored` : ''}`
        : 'Nothing entered yet.';
    };
    text.addEventListener('input', updatePreview);
    prefix.addEventListener('input', updatePreview);

    const form = h(
      'form',
      {
        onsubmit: async (event) => {
          event.preventDefault();
          result.replaceChildren();
          if (!person.value) {
            result.replaceChildren(banner('error', 'Choose who receives the cards.'));
            return;
          }
          const ids = [...new Set(entries())];
          if (!ids.length) {
            result.replaceChildren(banner('error', 'Type at least one ICCID.'));
            return;
          }
          submit.disabled = true;
          try {
            const out = await issueStockByIdentifiers(person.value, ids, reason.value.trim() || null);
            const lines = [];
            if (out.issued) lines.push(`${out.issued} card(s) issued.`);
            if (out.missing?.length) lines.push(`${out.missing.length} not found: ${out.missing.slice(0, 3).join(', ')}${out.missing.length > 3 ? '…' : ''}`);
            if (out.locked?.length) lines.push(`${out.locked.length} already assigned to a rep: ${out.locked.slice(0, 3).join(', ')}${out.locked.length > 3 ? '…' : ''}`);
            if (out.not_yours?.length) lines.push(`${out.not_yours.length} not yours to issue: ${out.not_yours.slice(0, 3).join(', ')}${out.not_yours.length > 3 ? '…' : ''}`);

            result.replaceChildren(
              banner(
                out.issued && !out.missing?.length && !out.not_yours?.length && !out.locked?.length
                  ? 'ok'
                  : 'error',
                lines.join(' '),
              ),
            );
            if (out.issued) {
              text.value = '';
              updatePreview();
              await load();
              drawCards();
            }
          } catch (error) {
            result.replaceChildren(banner('error', errorText(error)));
          } finally {
            submit.disabled = false;
          }
        },
      },
      h('label', { class: 'field' }, h('span', {}, 'Issue to'), person),
      h(
        'label',
        { class: 'field', style: { marginTop: '12px' } },
        h('span', {}, 'ICCID start (added to short lines)'),
        prefix,
      ),
      h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'ICCID tails (one per line)'), text),
      preview,
      h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'Reason (optional)'), reason),
      h('div', { style: { marginTop: '16px' } }, submit),
      h('div', { style: { marginTop: '12px' } }, result),
    );

    return h(
      'div',
      { class: 'panel', style: { maxWidth: '560px' } },
      h('h2', { style: { margin: '0 0 4px', fontSize: '16px' } }, 'Issue cards'),
      h(
        'p',
        { class: 'sub', style: { margin: '0 0 14px' } },
        'Type or paste the exact cards. Each must be in your holding; anything already registered, or held by someone else, is refused.',
      ),
      form,
    );
  }

  /** One batch, every card, filterable. */
  function openBatch(batch) {
    const filter = h('input', {
      type: 'search',
      placeholder: 'Filter ICCID or IMSI…',
      class: 'mono-input',
    });
    const info = h('p', { class: 'sub' }, 'Loading cards…');
    const list = h('div', { class: 'batch-cards' });

    let rows = [];

    const draw = () => {
      const term = String(filter.value ?? '').replace(/\D/g, '');
      const shown = term
        ? rows.filter((r) => String(r.iccid ?? '').includes(term) || String(r.imsi ?? '').includes(term))
        : rows;

      info.textContent = term
        ? `${shown.length} of ${rows.length} card(s) match ${term}`
        : `${rows.length} card(s) · ${rows.filter((r) => r.status === 'registered').length} registered`;

      list.replaceChildren(
        table(
          [
            { label: 'ICCID', value: (r) => h('span', { class: 'mono' }, r.iccid ?? '—') },
            { label: 'IMSI', value: (r) => h('span', { class: 'mono' }, r.imsi ?? '—') },
            { label: 'Status', value: (r) => r.status },
          ],
          shown,
          'No card matches that.',
        ),
      );
    };

    filter.addEventListener('input', draw);

    const overlay = h(
      'div',
      { class: 'modal-overlay' },
      h(
        'div',
        { class: 'modal wide', role: 'dialog', 'aria-modal': 'true' },
        h(
          'div',
          { class: 'modal-head' },
          h(
            'div',
            {},
            h('h2', {}, batch.code),
            h(
              'p',
              { class: 'cell-sub' },
              `${batch.units} card(s) · ${batch.remaining} in stock · ${batch.registered} registered`,
            ),
          ),
          h(
            'button',
            { class: 'icon-btn', type: 'button', 'aria-label': 'Close', onclick: () => overlay.remove() },
            icon('close', 18, 'ico', true),
          ),
        ),
        h('div', { class: 'search' }, icon('search', 15, 'ico', true), filter),
        info,
        list,
      ),
    );

    document.body.append(overlay);

    fetchBatchUnitsAll(batch.id)
      .then((result) => {
        rows = result;
        draw();
      })
      .catch((error) => {
        info.textContent = errorText(error);
      });
  }

  function receiveView() {
    // The shape rules live in iccid.js, so the picker, the reader and this view
    // cannot disagree about what an IMSI is.
    const kindOf = (ids) => (ids.length && ids.every(isImsi) ? 'imsi' : 'iccid');

    const empty = h('p', { class: 'sub' }, 'Nothing selected yet.');
    const summary = h('div', { class: 'load-summary-body' }, empty);

    const renderSummary = (ids) => {
      if (!ids.length) {
        summary.replaceChildren(h('p', { class: 'sub' }, 'Nothing selected yet.'));
        return;
      }
      // Null children render as the text "null", so they are dropped here.
      summary.replaceChildren(
        ...[
          h('div', { class: 'load-row' }, h('span', {}, 'Cards'), h('b', {}, String(ids.length))),
          h('div', { class: 'load-row' }, h('span', {}, 'First'), h('code', {}, ids[0])),
          h('div', { class: 'load-row' }, h('span', {}, 'Last'), h('code', {}, ids[ids.length - 1])),
          kindOf(ids) === 'imsi'
            ? h(
                'p',
                { class: 'hint', style: { marginTop: '10px' } },
                'These are IMSIs — the ICCIDs will be derived and attached.',
              )
            : null,
        ].filter(Boolean),
      );
    };

    const picker = identifierPicker({ onChange: renderSummary });

    const submit = h('button', { class: 'btn', type: 'submit' }, 'Load cards');
    const result = h('div', { style: { marginTop: '12px' } });

    const form = h(
      'form',
      {
        onsubmit: async (event) => {
          event.preventDefault();
          result.replaceChildren();
          const ids = picker.collect();
          if (!ids.length) {
            result.replaceChildren(banner('error', 'Nothing to load — check the first card or the list.'));
            return;
          }
          submit.disabled = true;
          try {
            const code = batchCode();

            const actualKind = kindOf(ids);

            const made = await receiveStockList(code, actualKind, ids);

            let paired = 0;
            const iccids = [];
            if (made > 0) {
              // A file with both columns wins; otherwise derive ICCID from IMSI.
              // A malformed pair (an IMSI sitting in the ICCID column, say) must
              // not stop the rest being derived.
              const fromFile = picker
                .collectPairs()
                .filter((pair) => isIccid(pair.iccid) && isImsi(pair.imsi));
              const pairs = fromFile.length
                ? fromFile
                : actualKind === 'imsi'
                  ? ids
                      .map((imsi) => {
                        const iccid = deriveIccid(imsi);
                        return iccid ? { imsi, iccid } : null;
                      })
                      .filter(Boolean)
                  : [];
              if (pairs.length) {
                const out = await pairStockUnits(pairs).catch(() => null);
                paired = Number(out?.paired ?? 0);
                for (const pair of pairs) iccids.push(pair.iccid);
              } else if (actualKind === 'iccid') {
                iccids.push(...ids);
              }
            }

            // Scans made before these cards existed claim them now, by ICCID.
            let linked = 0;
            let unmatched = 0;
            if (made > 0 && iccids.length) {
              const out = await linkScansToStock(iccids).catch(() => null);
              linked = Number(out?.linked ?? 0);
              unmatched = Number(out?.unmatched ?? 0);
            }

            if (made === 0) {
              // Nothing inserted: every card was already in stock. Still reconcile,
              // because an older scan may be waiting for exactly these cards.
              const already = await linkScansToStock(null).catch(() => null);
              result.replaceChildren(
                banner(
                  already?.linked
                    ? `Nothing new to load — ${already.linked} earlier scan(s) matched existing cards.`
                    : 'Nothing was loaded — those cards are already in inventory. Check the file for repeated numbers.',
                ),
              );
              await load();
              drawCards();
              return;
            }

            result.replaceChildren(
              banner(
                'ok',
                `${made} card(s) loaded.` +
                  (paired ? ` ${paired} ICCID(s) derived and attached.` : '') +
                  (linked ? ` ${linked} already scanned — matched.` : '') +
                  (!linked && unmatched ? ' None of them were scanned before.' : ''),
              ),
            );
            await load();
            drawCards();
          } catch (error) {
            result.replaceChildren(banner('error', errorText(error)));
          } finally {
            submit.disabled = false;
          }
        },
      },
      h('div', { style: { marginTop: '12px' } }, picker.el),
      h('div', { class: 'load-actions' }, submit),
      result,
    );

    return h(
      'div',
      { class: 'panel' },
      h('h2', { style: { margin: '0 0 4px', fontSize: '16px' } }, 'Load cards'),
      h(
        'p',
        { class: 'sub', style: { margin: '0 0 18px' } },
        'Load the batch you received — by range, by list, or from a file.',
      ),
      h(
        'div',
        { class: 'load-grid' },
        form,
        h(
          'aside',
          { class: 'load-summary' },
          h('h3', {}, 'This delivery'),
          summary,
        ),
      ),
      batchListSection(),
    );
  }

  /** Every batch loaded before, so a delivery can be reopened later. */
  /** Every batch loaded before, refreshable, with a delete action. */
  function batchListSection() {
    const slot = h('div', { class: 'batch-list' }, h('p', { class: 'sub' }, 'Loading batches…'));

    const refresh = () => {
      fetchBatches()
        .then((rows) => {
          const mine =
            profile.role === 'admin' ? rows : rows.filter((b) => b.created_by === profile.user_id);
          slot.replaceChildren(
            h(
              'div',
              {
                style: {
                  display: 'flex',
                  alignItems: 'center',
                  justifyContent: 'space-between',
                  gap: '12px',
                  margin: '22px 0 10px',
                },
              },
              h('h3', { style: { margin: '0', fontSize: '14px' } }, 'Batches'),
              h(
                'button',
                {
                  class: 'btn secondary sm',
                  type: 'button',
                  onclick: async (event) => {
                    const button = event.currentTarget;
                    button.disabled = true;
                    const label = button.textContent;
                    button.textContent = 'Matching…';
                    try {
                      const out = await linkScansToStock(null);
                      await load();
                      drawCards();
                      refresh();
                      statusSlot.replaceChildren(
                        banner(
                          'ok',
                          `${out.linked} scan(s) matched · ${out.already} already settled · ${out.unmatched} unmatched`,
                        ),
                      );
                    } catch (error) {
                      statusSlot.replaceChildren(banner('error', errorText(error)));
                    } finally {
                      button.textContent = label;
                      button.disabled = false;
                    }
                  },
                },
                'Reconcile scans',
              ),
            ),
            table(
              [
                {
                  label: 'Batch',
                  value: (b) =>
                    h(
                      'button',
                      { class: 'link-btn', type: 'button', onclick: () => openBatch(b) },
                      h('span', { class: 'cell-strong' }, b.code),
                    ),
                },
                { label: 'Loaded', value: (b) => new Date(b.received_at ?? b.created_at).toLocaleDateString() },
                { label: 'Cards', value: (b) => num(b.units) },
                { label: 'In stock', value: (b) => num(b.remaining) },
                { label: 'Registered', value: (b) => num(b.registered) },
                { label: 'By', value: (b) => b.created_by_name ?? '—' },
                {
                  label: '',
                  value: (b) =>
                    h(
                      'div',
                      { class: 'row-actions' },
                      h(
                        'button',
                        {
                          class: 'btn ghost sm',
                          type: 'button',
                          onclick: async (event) => {
                            const button = event.currentTarget;
                            if (!window.confirm(`Delete ${b.code}? Its ${b.units} card(s) leave inventory.`)) {
                              return;
                            }
                            button.disabled = true;
                            try {
                              const out = await deleteStockBatch(b.id, false);
                              await load();
                              drawCards();
                              refresh();
                              statusSlot.replaceChildren(
                                banner('ok', `${b.code} deleted (${out.deleted} card(s)).`),
                              );
                            } catch (error) {
                              if (/already scanned or written off/i.test(error.message)) {
                                const forced = window.confirm(
                                  error.message + '\n\nDelete anyway? The registrations keep their scan records.',
                                );
                                if (forced) {
                                  try {
                                    const out = await deleteStockBatch(b.id, true);
                                    await load();
                                    drawCards();
                                    refresh();
                                    statusSlot.replaceChildren(
                                      banner('ok', `${b.code} deleted (${out.deleted} card(s)).`),
                                    );
                                  } catch (inner) {
                                    window.alert(inner.message);
                                  }
                                }
                              } else {
                                window.alert(error.message);
                              }
                            } finally {
                              button.disabled = false;
                            }
                          },
                        },
                        'Delete',
                      ),
                    ),
                },
              ],
              mine,
              'No batches yet. Load a delivery above.',
            ),
          );
        })
        .catch((error) => {
          const missing = /schema cache|does not exist|Could not find the table/i.test(error.message ?? '');
          slot.replaceChildren(
            banner(
              'error',
              missing
                ? 'Batches need the v35 script: run scripts/schema_v35_batches.sql, then reload the schema cache.'
                : error.message,
            ),
          );
        });
    };

    refresh();
    return slot;
  }


  const requestsEntry = ['requests', 'Requests', () => requestsPanel({ profile, onChanged: load })];

  // Two steps for the daily job, then the tools nobody touches every day.
  const entries = [];
  if (canIssue) {
    entries.push([
      'assign',
      'Assign',
      () =>
        assignPanel({
          profile,
          onChanged: async () => {
            await refreshLive();
          },
        }),
    ]);
  }
  if (canIssue) entries.push(['load', 'Load', receiveView]);
  if (canIssue) {
    entries.push([
      'outlet',
      'Outlet stock',
      () => outletStockPanel({ profile, onChanged: async () => { await refreshLive(); } }),
    ]);
  }
  entries.push(['unassigned', 'Reconciliation', unassignedView]);
  if (canIssue) entries.push(['writeoff', 'Write off', () => writeOffPanel({ onChanged: load })]);
  entries.push(['returns', 'Returns', returnedCardsView]);
  entries.push(['writtenOff', 'Damaged / returned', writtenOffView]);
  /** Region stock: what every outlet in the region is holding in its outlet stock. */
  function regionStockView() {
    const slot = h('div', {}, h('p', { class: 'sub' }, 'Loading the region…'));
    const status = h('div', { style: { marginBottom: '12px' } });
    const myOutlets = outlets.filter(
      (o) => o.region_id === profile.region_id && o.id !== profile.outlet_id,
    );

    const loadRegion = () => {
      fetchRegionStock(300)
        .then((rows) =>
          slot.replaceChildren(
            table(
              [
                {
                  label: 'Outlet',
                  value: (r) => h('span', { class: 'cell-strong' }, r.outlet_name ?? '—'),
                },
                { label: 'ICCID', value: (r) => h('span', { class: 'mono' }, r.iccid ?? '—') },
                { label: 'IMSI', value: (r) => h('span', { class: 'mono' }, r.imsi ?? '—') },
                { label: 'Batch', value: (r) => r.batch_code ?? '—' },
                {
                  label: 'Move',
                  value: (r) =>
                    h(
                      'button',
                      {
                        class: 'btn ghost sm',
                        type: 'button',
                        onclick: async (event) => {
                          if (!myOutlets.length) {
                            status.replaceChildren(
                              banner('info', 'There is no other outlet in your region.'),
                            );
                            return;
                          }
                          const list = myOutlets
                            .map((o, i) => i + 1 + '. ' + o.name)
                            .join('\n');
                          const pick = window.prompt(
                            'Move ' + (r.iccid ?? r.imsi) + ' to which outlet?\n\n' + list,
                            '1',
                          );
                          const target = myOutlets[Number(pick) - 1];
                          if (!target) return;
                          const button = event.currentTarget;
                          button.disabled = true;
                          try {
                            const out = await movePoolCard(r.iccid ?? r.imsi, target.id);
                            status.replaceChildren(
                              banner('ok', 'Moved to ' + (out.outlet ?? target.name)),
                            );
                            loadRegion();
                          } catch (error) {
                            button.disabled = false;
                            status.replaceChildren(banner('error', errorText(error)));
                          }
                        },
                      },
                      'Move…',
                    ),
                },
              ],
              rows,
              'No card in the region stock yet.',
            ),
          ),
        )
        .catch((error) => slot.replaceChildren(banner('error', errorText(error))));
    };

    loadRegion();
    return h('div', {}, status, slot);
  }

  if (profile.role === 'supervisor') {
    entries.push(['region', 'Region stock', regionStockView]);
  }

  entries.push(['history', 'Card history', historyPanel]);
  if (profile.role === 'admin' || profile.role === 'supervisor') {
    entries.push(['outlets', 'By outlet', outletsView]);
  }
  if (STOCK_REQUESTS_ENABLED && canRequest) entries.unshift(requestsEntry);
  if (STOCK_REQUESTS_ENABLED && canIssue && !canRequest) entries.push(requestsEntry);

  // The strip is rebuilt on every change, so the active tab cannot drift out of
  // step with the content.
  const stripSlot = h('div', {});
  const renderTabs = () => {
    stripSlot.replaceChildren(
      tabs(entries.map(([k, label]) => [k, label]), tab, (value) => {
        if (tab === value) return;
        tab = value;
        renderTabs();
        draw();
      }),
    );
  };

  let drawToken = 0;
  async function draw() {
    const token = ++drawToken;
    statusSlot.replaceChildren();
    const entry = entries.find(([k]) => k === tab);
    const factory = entry?.[2] ?? balancesView;
    try {
      const view = await factory();
      if (token !== drawToken) return; // a newer tab was picked meanwhile
      bodySlot.replaceChildren(view ?? h('p', { class: 'sub' }, 'Nothing to show.'));
    } catch (error) {
      // A tab that throws must say so instead of leaving an empty panel.
      console.error('Inventory tab failed:', entry?.[0], error);
      if (token !== drawToken) return;
      bodySlot.replaceChildren(
        banner('error', `${entry?.[1] ?? 'This tab'} failed: ${error?.message ?? String(error)}`),
      );
    }
  }

  let cleanup = () => {};
  try {
    await load();
    drawCards();

    // Set up realtime subscriptions and caching
    cleanup = setupRealtime();

    mount(
      root,
      h(
        'div',
        {},
        h(
          'div',
          { class: 'page-head' },
          h('div', {}, h('h1', {}, 'Inventory'),           h(
              'p',
              { class: 'sub' },
              canRequest
                ? 'Load the cards you received, then assign them to your team.'
                : 'Cards, assignment and reconciliation.',
            ),
            // Refresh button and last updated timestamp
            h(
              'div',
              { class: 'page-head-actions' },
              h(
                'button',
                {
                  class: 'btn ghost sm',
                  type: 'button',
                  onclick: async () => {
                    await refreshLive();
                    lastUpdated = new Date();
                    rerenderTimestamp();
                  },
                },
                'Refresh',
              ),
              h(
                'span',
                { class: 'muted' },
                'Last updated: ',
                lastUpdated.toLocaleTimeString(),
              ),
            ),
          ),
        ),
        stripSlot,
        cardsSlot,
        h('div', { class: 'panel' }, statusSlot, bodySlot),
      ),
    );

    renderTabs();
    await loadOutletPool();
    if (loadError) statusSlot.replaceChildren(banner('error', loadError.message));
    draw();

    // Arriving from Requests: the approved rep's dialog opens by itself.
    try {
      const raw = sessionStorage.getItem('assignAfterApproval');
      if (raw) {
        sessionStorage.removeItem('assignAfterApproval');
        const pending = JSON.parse(raw);
        const rep = reps.find((r) => r.user_id === pending.userId);
        if (rep) {
          statusSlot.replaceChildren(
            banner(
              'ok',
              `${pending.quantity} card(s) went to ${pending.name ?? 'the rep'}. Assign more below if needed.`,
            ),
          );
          openAssignDialog({
            rep,
            holderId: profile.user_id,
            outletId: profile.outlet_id,
            onDone: async () => {
              await refreshLive();
            },
          });
        }
      }
    } catch (_) {
      // Nothing stored, nothing to open.
    }
  } catch (error) {
    // A thrown render used to leave the skeleton up forever, which looks like a
    // dead page. Show the failure with enough detail to act on.
    mount(
      root,
      h(
        'div',
        { class: 'panel' },
        h('h1', {}, 'Inventory'),
        banner('error', error?.message ?? String(error)),
        h('p', { class: 'hint' }, 'Open the browser console for the full stack.'),
      ),
    );
  } finally {
    // Clean up realtime subscriptions when the view unmounts
    cleanup();
  }
}
