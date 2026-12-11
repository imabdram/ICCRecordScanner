import { banner, card, h, icon, mount, rolePill, schemaHint, table, errorText } from '../ui.js';
import {
  fetchAvailableStock,
  fetchRepStockHistory,
  fetchRepStockStats,
  fetchRepHeldCards,
  fetchRepRequests,
  issueStockByIdentifiers,
  returnCardsFrom,
  returnAllFrom,
} from '../data.js';
import { deriveIccid } from '../iccid.js';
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
      fetch: (term, page, size) =>
        fetchAvailableStock(holderId, outletId, term, page, size),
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

  const stats = h(
    'div',
    { class: 'cards', style: { marginBottom: '14px' } },
    card('Given', num(rep.given), { accent: 'accent-red', foot: 'ever handed to him' }),
    card('Last issue', num(rep.last_issue), {
      foot: 'cards given last time',
    }),
    card('Remaining', num(rep.remaining), { accent: 'accent-amber', foot: 'not scanned yet' }),
    card('Scanned', num(rep.registered), { accent: 'accent-green', foot: 'registered with a customer' }),
    card('Damaged', num(rep.damaged), { accent: 'accent-red', foot: 'written off' }),
    card('Returned', num(rep.returned), { accent: '', foot: 'back to stock' }),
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
              const out = await returnAllFrom(rep.user_id, 'returned to leader');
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
    subtitle: `Given ${num(rep.given)} · remaining ${num(rep.remaining)} · scanned ${num(rep.registered)}`,
    body,
  });
}

export async function assignPanel({ profile, onChanged }) {
  const slot = h('div', {});
  const status = h('div', {});
  let reps = [];

  const load = async () => {
    status.replaceChildren();
    try {
      // The view filters inactive reps; this keeps the page right even if an
      // older view is still deployed.
      reps = (await fetchRepStockStats()).filter((r) => r.active !== false);
    } catch (error) {
      status.replaceChildren(banner('error', schemaHint(error, 'scripts/schema_v31_active_reps.sql')));
      reps = [];
    }
    draw();
  };

  const draw = () => {
    const totals = reps.reduce(
      (acc, r) => ({
        given: acc.given + Number(r.given ?? 0),
        remaining: acc.remaining + Number(r.remaining ?? 0),
        registered: acc.registered + Number(r.registered ?? 0),
        damaged: acc.damaged + Number(r.damaged ?? 0),
        returned: acc.returned + Number(r.returned ?? 0),
      }),
      { given: 0, remaining: 0, registered: 0, damaged: 0, returned: 0 },
    );

    const count = (value) =>
      h('span', { class: 'num-cell' + (Number(value ?? 0) === 0 ? ' zero' : '') }, num(value));

    const totalsLine = h(
      'div',
      { class: 'team-totals' },
      h('span', {}, 'Team · ', h('b', {}, num(reps.length)), ' reps'),
      h('span', {}, 'Given ', h('b', {}, num(totals.given))),

      h('span', {}, 'Remaining ', h('b', {}, num(totals.remaining))),
      h('span', {}, 'Scanned ', h('b', {}, num(totals.registered))),
      h('span', {}, 'Damaged ', h('b', {}, num(totals.damaged))),
      h('span', {}, 'Returned ', h('b', {}, num(totals.returned))),
    );

    const exportCsv = h(
      'button',
      {
        class: 'btn ghost sm',
        type: 'button',
        onclick: () => {
          const rows = [
            ['Sales rep', 'Outlet', 'Given', 'Last issue', 'Remaining', 'Scanned', 'Damaged', 'Returned'],
            ...reps.map((r) => [
              r.full_name || r.username,
              r.outlet_name ?? '',
              r.given ?? 0,
              r.last_issue ?? '',
              r.remaining ?? 0,
              r.registered ?? 0,
              r.damaged ?? 0,
              r.returned ?? 0,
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

    slot.replaceChildren(
      h(
        'div',
        { style: { display: 'flex', alignItems: 'center', gap: '12px' } },
        totalsLine,
        h('div', { style: { marginLeft: 'auto' } }, exportCsv),
      ),
      table(
        [
          {
            label: 'Person',
            value: (r) =>
              h(
                'div',
                {},
                h('span', { class: 'cell-strong' }, r.full_name || r.username),
                h(
                  'div',
                  { class: 'cell-sub' },
                  r.role === 'team_leader' ? 'team leader' : 'sales rep',
                ),
              ),
          },
          { label: 'Outlet', value: (r) => h('span', { class: 'cell-sub' }, r.outlet_name ?? '—') },
          { label: 'Given', value: (r) => count(r.given) },
          {
            // How many cards he was given the last time.
            label: 'Last issue',
            value: (r) =>
              r.last_issue == null
                ? h('span', { class: 'cell-sub' }, '—')
                : count(r.last_issue),
          },
          { label: 'Remaining', value: (r) => count(r.remaining) },
          { label: 'Scanned', value: (r) => count(r.registered) },
          { label: 'Damaged', value: (r) => count(r.damaged) },
          { label: 'Returned', value: (r) => count(r.returned) },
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
        reps,
        'No sales reps in your team yet. Ask an admin to add them under Users & Team.',
      ),
    );
  };

  await load();
  return h('div', {}, status, slot);
}
