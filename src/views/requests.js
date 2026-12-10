import { banner, h, pill, table } from '../ui.js';
import { fetchCardRequests, reviewCardRequest } from '../data.js';

const STATUS_TONE = { pending: 'neutral', approved: 'ok', rejected: 'off' };

/** Requests a rep sent his team leader: card orders and scanned-card approvals. */
export async function renderRequests(root, { profile }) {
  const status = h('div', {});
  const filter = h(
    'select',
    { 'aria-label': 'Status' },
    h('option', { value: 'pending', selected: true }, 'Pending'),
    h('option', { value: 'approved' }, 'Approved'),
    h('option', { value: 'rejected' }, 'Rejected'),
    h('option', { value: '' }, 'All'),
  );

  const slot = h('div', {});

  const load = async () => {
    status.replaceChildren();
    slot.replaceChildren(h('p', { class: 'sub' }, 'Loading requests…'));
    try {
      const rows = await fetchCardRequests(filter.value);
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
              value: (r) => pill(r.status, STATUS_TONE[r.status] ?? ''),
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
      slot.replaceChildren(banner('error', error.message));
    }
  };

  const decide = async (request, approve) => {
    let reason = null;
    if (!approve) {
      reason = window.prompt('Why are you rejecting it?');
      if (reason === null) return;
    }
    try {
      const out = await reviewCardRequest(request.id, approve, reason);
      status.replaceChildren(
        banner(
          'ok',
          approve
            ? `Approved · ${out.assigned ?? 0} card(s) assigned`
            : 'Request rejected',
        ),
      );
      await load();
    } catch (error) {
      status.replaceChildren(banner('error', error.message));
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
      status,
      slot,
    ),
  );

  root.replaceChildren(main);
}
