import { banner, card, h, icon, mount, pill, rolePill, schemaHint, table, errorText } from '../ui.js';
import {
  fetchAvailableStock,
  fetchRepStockHistory,
  fetchOutletTeamStats,
  fetchTree,
  fetchRepHeldCards,
  fetchRepRequests,
  issueStockByIdentifiers,
  returnCardsFrom,
  returnAllFrom,
} from '../data.js';
import { deriveIccid } from '../iccid.js';
import { INVENTORY_METRICS, inventorySummaryFromRow } from '../inventory-summary.js';
import { identifierPicker } from './identifier-picker.js';

const num = (v) => (v === undefined || v === null ? '0' : String(v));
const digits = (v) => String(v ?? '').replace(/\D/g, '');

/** Minimal dialog, matching the rest of the app. */
function openModal({ title, subtitle, body, size = 'normal' }) {
  const dialog = h(
    'div',
    {
      class: size === 'wide' ? 'modal wide' : 'modal',
      role: 'dialog',
      'aria-modal': 'true',
    },
    h(
      'div',
      { class: 'modal-head' },
      h('div', {}, h('h2', {}, title), subtitle ? h('p', { class: 'cell-sub' }, subtitle) : null),
      h(
        'button',
        { class: 'icon-btn', type: 'button', 'aria-label': 'Close', onclick: () => close() },
        icon('close', 18, 'ico', true),
      ),
    ),
    body,
  );
  const overlay = h(
    'div',
    { class: 'modal-overlay', onclick: (event) => event.target === overlay && close() },
    dialog,
  );
  const onKey = (event) => {
    if (event.key === 'Escape') close();
  };
  function close() {
    overlay.remove();
    document.removeEventListener('keydown', onKey);
  }
  document.addEventListener('keydown', onKey);
  document.body.append(overlay);
  return { close };
}

/** Assign dialog: the same three ways in, then one server call. */
export function openAssignDialog({ rep, holderId, outletId, onDone }) {
  const picker = identifierPicker({
    // Searching real stock, so a leader only picks cards he actually holds.
    search: {
      fetch: (term, page, size) => fetchAvailableStock(term, page, size),
    },
  });

  const feedback = h('div', { style: { marginTop: '10px' } });
  const summary = h('span', { class: 'assign-count' }, 'No cards selected');
  const submit = h('button', { class: 'btn', type: 'submit', disabled: true }, 'Assign');

  const sync = () => {
    const ids = picker.collect();
    summary.textContent = ids.length
      ? `${ids.length} card(s) selected`
      : 'No cards selected';
    summary.classList.toggle('on', ids.length > 0);
    submit.disabled = ids.length === 0;
    submit.textContent = ids.length ? `Assign ${ids.length} card(s)` : 'Assign';
  };

  picker.el.addEventListener('input', sync);
  picker.el.addEventListener('change', sync);
  picker.el.addEventListener('click', sync);
  sync();

  const form = h(
    'form',
    {
      onsubmit: async (event) => {
        event.preventDefault();
        feedback.replaceChildren();
        const ids = picker.collect();
        if (!ids.length) {
          feedback.replaceChildren(banner('error', 'Choose at least one card.'));
          return;
        }
        submit.disabled = true;
        try {
          const out = await issueStockByIdentifiers(rep.user_id, ids, 'assignment');
          const lines = [`${out.issued} card(s) assigned.`];
          if (out.missing?.length) lines.push(`${out.missing.length} not found in your stock.`);
          if (out.not_yours?.length) lines.push(`${out.not_yours.length} not yours.`);
          if (out.locked?.length) lines.push(`${out.locked.length} already with a rep.`);
          feedback.replaceChildren(banner(out.issued ? 'ok' : 'error', lines.join(' ')));
          if (out.issued) {
            picker.reset();
            sync();
            await onDone?.();
          }
        } catch (error) {
          feedback.replaceChildren(banner('error', errorText(error)));
        } finally {
          submit.disabled = picker.collect().length === 0;
        }
      },
    },
    picker.el,
    h(
      'div',
      { class: 'assign-foot' },
      summary,
      h('div', { class: 'assign-actions' }, submit),
    ),
    feedback,
  );

  return openModal({
    size: 'wide',
    title: `Assign cards to ${rep.full_name || rep.username}`,
    subtitle: `Holds ${num(rep.remaining)} · scanned ${num(rep.registered)}`,
    body: form,
  });
}

/** Rep detail: the numbers and the history behind them. */
export function openRepDetail({ rep, onChanged }) {
  const body = h('div', {});

  const summary = inventorySummaryFromRow(rep);
  const stats = h(
    'div',
    { class: 'cards inventory-summary', style: { marginBottom: '14px' } },
    ...INVENTORY_METRICS.map((metric) =>
      card(metric.label, summary[metric.key], {
        accent: metric.history ? 'history' : '',
        foot: summary[metric.key] ? metric.foot : metric.empty,
      }),
    ),
  );

  // -------------------------------------------------- cards with him now --
  const heldSlot = h('div', {}, h('p', { class: 'sub' }, 'Loading cards…'));

  const loadHeld = async () => {
    try {
      const cards = await fetchRepHeldCards(rep.user_id);
      if (!cards.length) {
        heldSlot.replaceChildren(
          h('p', { class: 'cell-sub' }, 'No unscanned cards with him.'),
        );
        return;
      }

      heldSlot.replaceChildren(
        h(
          'div',
          { class: 'held-list' },
          ...cards.map((cardRow) =>
            h(
              'div',
              { class: 'held-row' },
              h('span', { class: 'mono' }, cardRow.iccid ?? cardRow.imsi ?? '—'),
              h('span', { class: 'cell-sub' }, cardRow.imsi ?? ''),
              h(
                'button',
                {
                  class: 'btn ghost sm',
                  type: 'button',
                  onclick: async (event) => {
                    const button = event.currentTarget;
                    if (!window.confirm('Take this card back?')) return;
                    button.disabled = true;
                    try {
                      await returnCardsFrom(rep.user_id, [
                        cardRow.iccid ?? cardRow.imsi,
                      ]);
                      await loadHeld();
                      onChanged?.();
                    } catch (error) {
                      window.alert(error.message);
                      button.disabled = false;
                    }
                  },
                },
                'Return',
              ),
            ),
          ),
        ),
      );
    } catch (error) {
      heldSlot.replaceChildren(banner('error', errorText(error)));
    }
  };

  // ------------------------------------------------------------ history --
  const PAGE = 5;
  let page = 0;
  let rows = [];
  const historySlot = h('div', {}, h('p', { class: 'sub' }, 'Loading history…'));
  const pagerSlot = h('div', { class: 'pick-pager' });

  const drawHistory = () => {
    const pages = Math.max(1, Math.ceil(rows.length / PAGE));
    page = Math.min(page, pages - 1);
    const slice = rows.slice(page * PAGE, page * PAGE + PAGE);

    historySlot.replaceChildren(
      table(
        [
          { label: 'When', value: (r) => new Date(r.occurred_at).toLocaleDateString() },
          {
            label: 'Card',
            value: (r) => h('span', { class: 'mono' }, r.iccid ?? r.imsi ?? '—'),
          },
          {
            label: 'What',
            value: (r) =>
              r.action === 'scanned by another rep'
                ? h('span', { class: 'flag' }, r.action)
                : r.action,
          },
        ],
        slice,
        'No movements yet.',
      ),
    );

    const numbers = [];
    const first = Math.max(0, Math.min(page - 2, pages - 5));
    for (let i = first; i < Math.min(pages, first + 5); i += 1) numbers.push(i);

    pagerSlot.replaceChildren(
      h(
        'div',
        { class: 'pager-pages' },
        h(
          'button',
          {
            class: 'page-btn',
            type: 'button',
            disabled: page === 0,
            onclick: () => {
              page -= 1;
              drawHistory();
            },
          },
          '‹',
        ),
        ...numbers.map((n) =>
          h(
            'button',
            {
              class: 'page-btn' + (n === page ? ' active' : ''),
              type: 'button',
              onclick: () => {
                page = n;
                drawHistory();
              },
            },
            String(n + 1),
          ),
        ),
        h(
          'button',
          {
            class: 'page-btn',
            type: 'button',
            disabled: page >= pages - 1,
            onclick: () => {
              page += 1;
              drawHistory();
            },
          },
          '›',
        ),
      ),
      h('span', { class: 'hint' }, `${rows.length} movement(s)`),
    );
    pagerSlot.style.display = pages > 1 ? '' : 'none';
  };

  const requestsSlot = h('div', {}, h('p', { class: 'sub' }, 'Loading requests…'));

  fetchRepRequests(rep.user_id)
    .then((rows) => {
      requestsSlot.replaceChildren(
        rows.length
          ? table(
              [
                { label: 'When', value: (r) => new Date(r.created_at).toLocaleDateString() },
                {
                  label: 'Request',
                  value: (r) =>
                    r.kind === 'scan'
                      ? `Approve ${r.quantity} scanned`
                      : `Order ${r.quantity}`,
                },
                { label: 'Status', value: (r) => pill(r.status, r.status === 'approved' ? 'ok' : r.status === 'rejected' ? 'off' : 'neutral') },
                {
                  label: 'By',
                  value: (r) => (r.reviewer_name ? r.reviewer_name : '—'),
                },
              ],
              rows,
              'No requests from this rep yet.',
            )
          : h('p', { class: 'cell-sub' }, 'No requests from this rep yet.'),
      );
    })
    .catch(() => requestsSlot.replaceChildren());

  fetchRepStockHistory(rep.user_id)
    .then((list) => {
      rows = list;
      drawHistory();
    })
    .catch((error) =>
      historySlot.replaceChildren(
        banner('error', schemaHint(error, 'scripts/schema_v32_rep_history.sql')),
      ),
    );

  // ------------------------------------------------------------- layout --
  const returnAll = h('div', { style: { marginBottom: '10px' } });
  if (rep.remaining > 0) {
    returnAll.append(
      h(
        'button',
        {
          class: 'btn secondary sm',
          type: 'button',
          onclick: async (event) => {
            const button = event.currentTarget;
            if (
              !window.confirm(
                `Take ${rep.remaining} unscanned card(s) back from ${rep.full_name || rep.username}?`,
              )
            ) {
              return;
            }
            button.disabled = true;
            try {
              const out = await returnAllFrom(rep.user_id, 'returned to counter manager');
              button.replaceWith(
                banner(
                  'ok',
                  `${out.returned} card(s) returned` +
                    (out.already_scanned?.length
                      ? ` · ${out.already_scanned.length} already scanned, left with him`
                      : ''),
                ),
              );
              await loadHeld();
              onChanged?.();
            } catch (error) {
              button.replaceWith(banner('error', errorText(error)));
            }
          },
        },
        `Return all ${rep.remaining} card(s)`,
      ),
    );
  }

  body.append(
    h(
      'div',
      { class: 'sub', style: { marginBottom: '10px' } },
      `${rep.outlet_name ?? '—'} · ${rep.region_name ?? '—'}`,
    ),
    stats,
    returnAll,
    h('h3', { style: { margin: '6px 0 8px', fontSize: '14px' } }, 'Cards with him now'),
    heldSlot,
    h('h3', { style: { margin: '18px 0 8px', fontSize: '14px' } }, 'Requests'),
    requestsSlot,
    h('h3', { style: { margin: '18px 0 8px', fontSize: '14px' } }, 'History'),
    historySlot,
    pagerSlot,
  );

  loadHeld();

  return openModal({
    size: 'wide',
    title: rep.full_name || rep.username,
    subtitle: `Assigned ${num(summary.totalGiven)} · Remain ${num(summary.available)} · Scanned ${num(summary.scanned)} · Returned ${num(summary.returned)} · Damaged ${num(summary.damaged)}`,
    body,
  });
}

export async function assignPanel({ profile, onChanged }) {
  const slot = h('div', {});
  const status = h('div', {});
  let reps = [];
  let searchTerm = '';
  let outlets = [];
  let selectedOutlet = profile.outlet_id ?? '';

  const countSlot = h('span', { class: 'hint' });
  const tableSlot = h('div', {});
  const searchInput = h('input', {
    type: 'search',
    placeholder: 'Search name, phone, outlet or role...',
    'aria-label': 'Search people',
    oninput: (event) => {
      searchTerm = event.target.value.trim().toLowerCase();
      paint();
    },
  });
  const outletSelect = h('select', {
    class: 'outlet-select',
    'aria-label': 'Outlet team',
    title: 'Show the team of another outlet',
    onchange: (event) => {
      selectedOutlet = event.target.value;
      load();
    },
  });
  const exportCsv = h(
    'button',
    {
      class: 'btn ghost sm',
      type: 'button',
      onclick: () => {
        const rows = [
          ['Sales rep', 'Phone', 'Outlet', ...INVENTORY_METRICS.map((m) => m.label)],
          ...reps.map((r) => [
            r.full_name || r.username,
            r.phone ?? '',
            r.outlet_name ?? '',
            ...INVENTORY_METRICS.map((m) => r[m.key] ?? 0),
          ]),
        ];
        const csv = rows
          .map((row) => row.map((cell) => '"' + String(cell).replace(/"/g, '""') + '"').join(','))
          .join('\r\n');
        const url = URL.createObjectURL(new Blob([csv], { type: 'text/csv;charset=utf-8' }));
        const a = h('a', { href: url, download: 'inventory-team.csv' });
        document.body.append(a);
        a.click();
        a.remove();
        URL.revokeObjectURL(url);
      },
    },
    'Export CSV',
  );

  slot.append(
    h(
      'div',
      { class: 'list-head' },
      countSlot,
      h('div', { class: 'list-search' }, icon('search', 16, 'ico', true), searchInput),
      h('label', { class: 'outlet-picker' }, h('span', {}, 'Outlet'), outletSelect),
      h('div', { class: 'list-head-action' }, exportCsv),
    ),
    tableSlot,
  );

  const load = async () => {
    status.replaceChildren();
    try {
      // One source for the table AND the cards: the same scoped stock stats view.
      // It includes the Counter Manager's own cards (and team leaders a supervisor
      // oversees), so the rows add up exactly to the six card totals above.
      if (!outlets.length) {
        let tree = { outlets: [] };
        try { tree = await fetchTree(); } catch (_) { /* fall back to own outlet */ }
        outlets = (tree?.outlets ?? []).map((o) => ({ id: o.id, name: o.name || o.outlet_name || 'Outlet' }));
        if (profile.outlet_id && !outlets.some((o) => o.id === profile.outlet_id)) {
          outlets.unshift({ id: profile.outlet_id, name: profile.outlet_name || 'My outlet' });
        }
        if (!outlets.some((o) => o.id === selectedOutlet) && outlets[0]) selectedOutlet = outlets[0].id;
        outletSelect.replaceChildren(
          ...outlets.map((o) => h('option', { value: o.id, selected: o.id === selectedOutlet }, o.name)),
        );
        outletSelect.value = selectedOutlet;
      }
      const stats = await fetchOutletTeamStats(selectedOutlet || null);
      reps = stats
        .filter((r) => r.active !== false)
        .map((r) => ({ ...r, ...inventorySummaryFromRow(r) }));
    } catch (error) {
      status.replaceChildren(banner('error', schemaHint(error, 'scripts/schema_v111_outlet_team_stats.sql')));
      reps = [];
    }
    paint();
  };

  const paint = () => {
    const currentOutlet = outlets.find((o) => o.id === selectedOutlet);
    const scopeWords = 'in ' + (currentOutlet?.name || profile.outlet_name || 'this outlet');

    const q = searchTerm;
    const visible = q
      ? reps.filter((r) =>
          [
            r.full_name,
            r.username,
            r.outlet_name,
            r.phone,
            r.role === 'team_leader' ? 'counter manager' : 'sales rep',
          ].some((value) => String(value ?? '').toLowerCase().includes(q)),
        )
      : reps;

    countSlot.textContent =
      'Everyone holding cards ' + scopeWords + ' · ' + num(reps.length) + (reps.length === 1 ? ' person' : ' people') +
      (q ? ' · ' + num(visible.length) + ' matching' : '');

    const count = (value) =>
      h('span', { class: 'num-cell' + (Number(value ?? 0) === 0 ? ' zero' : '') }, num(value));

    mount(
      tableSlot,
      table(
        [
          {
            label: 'Person',
            value: (r) =>
              h(
                'div',
                {},
                h('span', { class: 'cell-strong' }, (r.full_name || r.username) + (r.user_id === profile.user_id ? ' (you)' : '')),

                h(
                  'div',
                  { class: 'cell-sub' },
                  r.role === 'team_leader' ? 'Counter manager' : 'Sales rep',
                ),
              ),
          },
          { label: 'Phone', value: (r) => h('span', { class: 'cell-phone num' }, r.phone || '—') },
          ...INVENTORY_METRICS.map((metric) => ({
            label: metric.label,
            value: (r) => count(r[metric.key]),
          })),
          {
            label: '',
            value: (r) =>
              h(
                'div',
                { class: 'row-actions' },
                h(
                  'button',
                  {
                    class: 'btn ghost sm',
                    type: 'button',
                    onclick: () => openRepDetail({ rep: r, onChanged: async () => { await load(); onChanged?.(); } }),
                  },
                  'History',
                ),
                profile.role === 'team_leader' && r.role === 'team_leader'
                  ? h('span', { class: 'hint' }, 'admin only')
                  : h(
                      'button',
                      {
                        class: 'btn secondary sm',
                        type: 'button',
                        onclick: () =>
                          openAssignDialog({
                            rep: r,
                            holderId: profile.user_id,
                            outletId: profile.outlet_id,
                            onDone: async () => {
                              await load();
                              onChanged?.();
                            },
                          }),
                      },
                      'Assign',
                    ),
              ),
          },
        ],
        visible,
        reps.length === 0
          ? 'No cards held in your scope yet.'
          : 'No one matches "' + searchInput.value.trim() + '". Clear the search to see everyone.',
      ),
    );
  };

  await load();
  return h('div', {}, status, slot);
}