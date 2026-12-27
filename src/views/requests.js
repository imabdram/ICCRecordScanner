import { banner, h, pill, table, errorText } from '../ui.js';
import { adoptScan, fetchCardRequests, fetchStockUnassigned, reviewCardRequest } from '../data.js';

const STATUS_TONE = { pending: 'neutral', approved: 'ok', rejected: 'off' };

/** Requests a rep sent his counter manager: card orders and scanned-card approvals. */
export async function renderRequests(root, { profile, go }) {
  const status = h('div', {});
  const countsLine = h('p', { class: 'hint', style: { margin: '0 0 10px' } }, '');
  const filter = h(
    'select',
    { 'aria-label': 'Status' },
    // History first: most visits are "what happened?", not "what is left?".
    h('option', { value: '', selected: true }, 'All'),
    h('option', { value: 'pending' }, 'Pending'),
    h('option', { value: 'approved' }, 'Approved'),
    h('option', { value: 'rejected' }, 'Rejected'),
  );

  const slot = h('div', {});

  const load = async () => {
    status.replaceChildren();
    slot.replaceChildren(h('p', { class: 'sub' }, 'Loading requests…'));
    try {
      // One request, filtered in memory: two round trips felt like a hang.
      const all = await fetchCardRequests('');
      const rows = filter.value
        ? all.filter((r) => r.status === filter.value)
        : all;

      const tally = (state) => all.filter((r) => r.status === state).length;
      countsLine.textContent =
        all.length === 0
          ? 'No requests yet.'
          : `All ${all.length} · pending ${tally('pending')} · approved ${tally(
              'approved',
            )} · rejected ${tally('rejected')}`;

      slot.replaceChildren(
        table(
          [
            {
              label: 'Rep',
              value: (r) =>
                h(
                  'div',
                  {},
                  h('div', { class: 'cell-strong' }, r.requester_name ?? '—'),
                  h('div', { class: 'cell-sub' }, r.outlet_name ?? ''),
                ),
            },
            {
              label: 'Request',
              value: (r) =>
                r.kind === 'scan'
                  ? `Approve ${r.quantity} scanned card(s)`
                  : r.kind === 'return'
                    ? `Return ${r.quantity} card(s)`
                    : `Order ${r.quantity} card(s)`,
            },
            { label: 'Purpose', value: (r) => r.purpose ?? '—' },
            {
              label: 'Cards',
              value: (r) =>
                r.kind === 'scan' && (r.identifiers ?? []).length
                  ? h(
                      'div',
                      { class: 'mono', style: { fontSize: '12px' } },
                      `${(r.identifiers ?? []).slice(0, 3).join(', ')}${
                        (r.identifiers ?? []).length > 3 ? '…' : ''
                      }`,
                    )
                  : '—',
            },
            { label: 'Submitted', value: (r) => new Date(r.created_at).toLocaleString() },
            {
              label: 'Status',
              value: (r) =>
                h(
                  'div',
                  {},
                  pill(r.status, STATUS_TONE[r.status] ?? ''),
                  r.reject_reason
                    ? h('div', { class: 'cell-sub' }, r.reject_reason)
                    : null,
                ),
            },
            {
              // Who decided, and when: the history of the request.
              label: 'Reviewed',
              value: (r) =>
                r.reviewed_at
                  ? h(
                      'div',
                      {},
                      h('div', {}, new Date(r.reviewed_at).toLocaleString()),
                      h('div', { class: 'cell-sub' }, r.reviewer_name ?? '—'),
                    )
                  : h('span', { class: 'cell-sub' }, '—'),
            },
            {
              label: '',
              value: (r) =>
                r.status !== 'pending'
                  ? h('span', { class: 'hint' }, r.reviewer_name ? `by ${r.reviewer_name}` : '')
                  : h(
                      'div',
                      { class: 'row-actions' },
                      h(
                        'button',
                        {
                          class: 'btn secondary sm',
                          type: 'button',
                          onclick: () => decide(r, false),
                        },
                        'Reject',
                      ),
                      h(
                        'button',
                        {
                          class: 'btn sm',
                          type: 'button',
                          onclick: () => decide(r, true),
                        },
                        'Approve',
                      ),
                    ),
            },
          ],
          rows,
          'Nothing waiting.',
        ),
      );
    } catch (error) {
      slot.replaceChildren(banner('error', errorText(error)));
    }
  };

  const decide = async (request, approve) => {
    let reason = null;
    if (!approve) {
      reason = window.prompt('Why are you rejecting it?');
      if (reason === null) return;
    } else if (request.kind === 'return') {
      // the reason is stored on the movement, so the history explains the return
      reason = window.prompt('Why is the card coming back? (optional)') || null;
    }
    try {
      const out = await reviewCardRequest(request.id, approve, reason);

      if (approve && out.status === 'approved') {
        // Send the leader straight to the assign dialog for that rep: the cards
        // are already his, this is where a top-up happens.
        try {
          sessionStorage.setItem(
            'assignAfterApproval',
            JSON.stringify({
              userId: request.requested_by,
              quantity: out.assigned ?? request.quantity,
              name: request.requester_name,
            }),
          );
        } catch (_) {
          // Private mode: the dialog just won't pre-open.
        }
        status.replaceChildren(
          banner(
            'ok',
            `Approved · ${out.assigned ?? 0} of ${out.requested ?? 0} card(s) assigned`,
          ),
        );
        await load();
        go?.('inventory');
        return;
      }

      status.replaceChildren(
        banner('ok', approve ? 'Approved' : 'Request rejected'),
      );
      await load();
    } catch (error) {
      const message = errorText(error);
      // A constraint failure here means the approval function is out of date.
      const hint = message.includes('stock_registered_needs_scan')
        ? 'Approval is refused by an old database rule — run scripts/schema_v71_approve_scan_safe.sql in Supabase, then try again.'
        : message;
      status.replaceChildren(banner('error', hint));
    }
  };

  filter.addEventListener('change', load);
  await load();

  const main = h(
    'div',
    {},
    h(
      'div',
      { class: 'page-head' },
      h(
        'div',
        {},
        h('h1', {}, 'Requests'),
        h(
          'p',
          { class: 'sub' },
          profile.role === 'team_leader'
            ? 'What your team is asking for.'
            : 'Card requests across the organisation.',
        ),
      ),
    ),
    h(
      'div',
      { class: 'panel' },
      h('div', { class: 'toolbar' }, h('span', { class: 'hint' }, 'Status'), filter),
      countsLine,
      status,
      slot,
    ),
  );

  // A rep scanned a card inventory has never seen. One click creates it, gives it
  // to him and registers it.
  const missing = h('div', {});
  (async () => {
    try {
      const rows = (await fetchStockUnassigned()).filter((r) => !r.unit_status);
      if (!rows.length) return;
      missing.replaceChildren(
        h(
          'section',
          { class: 'panel', style: { marginBottom: '16px' } },
          h('h2', { style: { margin: '0 0 4px' } }, 'Scanned, not in stock'),
          h(
            'p',
            { class: 'sub', style: { marginTop: '0' } },
            'Add to stock creates the card, gives it to the rep and registers it.',
          ),
          table(
            [
              { label: 'ICCID', value: (r) => h('span', { class: 'mono cell-strong' }, r.iccid) },
              { label: 'Scanned by', value: (r) => r.sales_rep_name ?? '—' },
              {
                label: 'When',
                value: (r) =>
                  r.created_at ? new Date(r.created_at).toLocaleString() : '—',
              },
              {
                label: '',
                value: (r) =>
                  h(
                    'button',
                    {
                      class: 'btn secondary sm',
                      type: 'button',
                      onclick: async (event) => {
                        const button = event.currentTarget;
                        button.disabled = true;
                        try {
                          const out = await adoptScan(r.iccid);
                          missing.replaceChildren(
                            banner(
                              'ok',
                              out.adopted
                                ? r.iccid + ' added and registered to ' + out.rep
                                : r.iccid + ' was already his card',
                            ),
                          );
                          await load();
                        } catch (error) {
                          button.disabled = false;
                          missing.replaceChildren(banner('error', errorText(error)));
                        }
                      },
                    },
                    'Add to stock',
                  ),
              },
            ],
            rows,
            'Nothing waiting.',
          ),
        ),
      );
    } catch (_) {
      // leave it empty
    }
  })();

  main.append(missing);
  root.replaceChildren(main);
}
