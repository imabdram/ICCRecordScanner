import { banner, errorText, h, table } from '../ui.js';
import {
  fetchOutletStock,
  fetchRepStockStats,
  issueStockByIdentifiers,
  leaderAddToStock,
} from '../data.js';

const PAGE = 50;

/**
 * The outlet pool as a list you can act on: search, then hand a card to a rep
 * without leaving the page.
 */
export function outletStockPanel({ profile, onChanged = null, onAddCards = null }) {
  const slot = h('div', {}, h('p', { class: 'sub' }, 'Loading the outlet stock…'));
  const status = h('div', { style: { marginBottom: '12px' } });
  const countLabel = h('span', { class: 'hint' }, '');

  const search = h('input', {
    type: 'search',
    placeholder: 'Search ICCID or IMSI…',
    class: 'mono-input',
    oninput: () => {
      clearTimeout(search._timer);
      search._timer = setTimeout(() => load(0), 250);
    },
  });

  let page = 0;
  let total = 0;

  /** Pick a rep, then issue the card to him. */
  const assignCard = async (row) => {
    const key = row.iccid || row.imsi;
    if (!key) return;
    status.replaceChildren();

    let people = [];
    try {
      people = (await fetchRepStockStats()).filter((u) => u.role === 'sales_rep');
    } catch (error) {
      status.replaceChildren(banner('error', errorText(error)));
      return;
    }
    if (!people.length) {
      status.replaceChildren(banner('error', 'No sales reps to assign to.'));
      return;
    }

    const select = h(
      'select',
      { class: 'select' },
      ...people.map((u) => h('option', { value: u.user_id }, u.full_name || u.username)),
    );

    const overlay = h(
      'div',
      {
        class: 'modal-overlay',
        onclick: (event) => {
          if (event.target === overlay) overlay.remove();
        },
      },
      h(
        'div',
        { class: 'modal', role: 'dialog', 'aria-modal': 'true' },
        h(
          'div',
          { class: 'modal-head' },
          h(
            'div',
            {},
            h('h2', {}, 'Assign ' + key),
            h('p', { class: 'cell-sub' }, 'Choose the rep who receives it.'),
          ),
        ),
        h('label', { class: 'field' }, h('span', {}, 'Rep'), select),
        h(
          'div',
          { class: 'modal-actions' },
          h(
            'button',
            { class: 'btn ghost', type: 'button', onclick: () => overlay.remove() },
            'Cancel',
          ),
          h(
            'button',
            {
              class: 'btn',
              type: 'button',
              onclick: async (event) => {
                const button = event.currentTarget;
                button.disabled = true;
                const rep = people.find((u) => u.user_id === select.value);
                try {
                  const out = await issueStockByIdentifiers(rep.user_id, [key]);
                  const issued = Number(out?.issued ?? 0);
                  overlay.remove();
                  // Say exactly why nothing moved; "not yours" and "locked" are
                  // different problems and the server reports them separately.
                  const reasons = [
                    out?.not_yours?.length ? `${out.not_yours.length} not yours to give` : '',
                    out?.locked?.length ? `${out.locked.length} already with a rep` : '',
                    out?.missing?.length ? `${out.missing.length} not in stock` : '',
                  ].filter(Boolean);
                  status.replaceChildren(
                    banner(
                      issued > 0 ? 'ok' : 'error',
                      issued > 0
                        ? 'Assigned to ' + (rep.full_name || rep.username)
                        : 'Not assigned' + (reasons.length ? ' — ' + reasons.join(', ') : '.'),
                    ),
                  );
                  await load(page);
                  onChanged?.();
                } catch (error) {
                  button.disabled = false;
                  overlay.append(banner('error', errorText(error)));
                }
              },
            },
            'Assign',
          ),
        ),
      ),
    );

    document.body.append(overlay);
  };

  const draw = (rows) => {
    const pager = h(
      'div',
      { class: 'row-actions', style: { justifyContent: 'flex-end', marginTop: '10px' } },
      h(
        'button',
        {
          class: 'btn ghost sm',
          type: 'button',
          disabled: page === 0,
          onclick: () => load(page - 1),
        },
        'Previous',
      ),
      h(
        'span',
        { class: 'hint' },
        rows.length ? `${page * PAGE + 1}–${page * PAGE + rows.length} of ${total}` : '',
      ),
      h(
        'button',
        {
          class: 'btn ghost sm',
          type: 'button',
          disabled: (page + 1) * PAGE >= total,
          onclick: () => load(page + 1),
        },
        'Next',
      ),
    );

    countLabel.textContent = `${total} card(s) in the outlet stock`;

    slot.replaceChildren(
      ...[
      table(
        [
          { label: 'ICCID', value: (r) => h('span', { class: 'mono cell-strong' }, r.iccid ?? '—') },
          { label: 'IMSI', value: (r) => h('span', { class: 'mono' }, r.imsi ?? '—') },
          { label: 'Outlet', value: (r) => r.outlet_name ?? '—' },
          { label: 'Batch', value: (r) => r.batch_code ?? '—' },
          {
            label: 'Loaded',
            value: (r) => (r.created_at ? new Date(r.created_at).toLocaleDateString() : '—'),
          },
          {
            label: '',
            value: (r) =>
              h(
                'button',
                { class: 'btn secondary sm', type: 'button', onclick: () => assignCard(r) },
                'Assign',
              ),
          },
        ],
        rows,
        'The outlet stock is empty — every card is assigned.',
      ),
      rows.length ? pager : null,
      ].filter(Boolean),
    );
  };

  const load = async (next) => {
    page = Math.max(next, 0);
    try {
      const { rows, total: count } = await fetchOutletStock(search.value.trim(), page, PAGE);
      total = count;
      draw(rows);
    } catch (error) {
      slot.replaceChildren(banner('error', errorText(error)));
    }
  };

  load(0);

  /** Cards the leader holds that inventory has never seen. */
  const addCards = () => {
    const input = h('textarea', {
      class: 'mono-input paste-list',
      rows: 5,
      placeholder: 'One ICCID per line (or separated by commas):\n89252637900010581588',
    });
    const feedback = h('div', { style: { marginTop: '8px' } });

    const overlay = h(
      'div',
      {
        class: 'modal-overlay',
        onclick: (event) => {
          if (event.target === overlay) overlay.remove();
        },
      },
      h(
        'div',
        { class: 'modal', role: 'dialog', 'aria-modal': 'true' },
        h(
          'div',
          { class: 'modal-head' },
          h(
            'div',
            {},
            h('h2', {}, 'Add cards to your stock'),
            h(
              'p',
              { class: 'cell-sub' },
              'Cards that were never loaded. They join this outlet\u2019s stock.',
            ),
          ),
        ),
        input,
        feedback,
        h(
          'div',
          { class: 'modal-actions' },
          h(
            'button',
            { class: 'btn ghost', type: 'button', onclick: () => overlay.remove() },
            'Cancel',
          ),
          h(
            'button',
            {
              class: 'btn',
              type: 'button',
              onclick: async (event) => {
                const button = event.currentTarget;
                const ids = String(input.value)
                  .split(/[^0-9]+/)
                  .map((v) => v.trim())
                  .filter(Boolean);
                if (!ids.length) {
                  feedback.replaceChildren(banner('error', 'Type at least one ICCID.'));
                  return;
                }
                button.disabled = true;
                try {
                  const out = await leaderAddToStock(ids);
                  const added = Number(out.added ?? 0);
                  const already = (out.already ?? []).length;
                  const invalid = (out.invalid ?? []).length;
                  feedback.replaceChildren(
                    banner(
                      added ? 'ok' : 'error',
                      [
                        added + ' added',
                        already ? already + ' already in the system' : '',
                        invalid ? invalid + ' not a valid ICCID' : '',
                      ]
                        .filter(Boolean)
                        .join(' · '),
                    ),
                  );
                  if (added) {
                    await load(page);
                    onChanged?.();
                  }
                } catch (error) {
                  feedback.replaceChildren(banner('error', errorText(error)));
                } finally {
                  button.disabled = false;
                }
              },
            },
            'Add',
          ),
        ),
      ),
    );

    document.body.append(overlay);
  };

  return h(
    'div',
    {},
    h(
      'div',
      { class: 'panel-head', style: { gap: '12px', marginBottom: '10px' } },
      h('div', { style: { flex: '1 1 260px' } }, search, countLabel),
      h(
        'button',
        { class: 'btn secondary sm', type: 'button', onclick: onAddCards ?? addCards },
        'Add cards to stock',
      ),
    ),
    status,
    slot,
  );
}
