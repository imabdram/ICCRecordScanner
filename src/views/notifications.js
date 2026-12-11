import { banner, h, pill } from '../ui.js';
import { fetchNotifications } from '../data.js';

const TONE = { order: 'role', approval: 'leader', unassigned: 'off' };
const LABEL = { order: 'Order', approval: 'Approval', unassigned: 'Reconcile' };

/** Everything waiting for this person, in one place. */
export async function renderNotifications(root, { profile, go }) {
  const slot = h('div', {}, h('p', { class: 'sub' }, 'Loading…'));

  const load = async () => {
    try {
      const items = await fetchNotifications();
      slot.replaceChildren(
        items.length
          ? h(
              'div',
              { class: 'notify-list' },
              ...items.map((n) =>
                h(
                  'button',
                  { class: 'notify-row', onclick: () => go?.(n.view) },
                  h('span', { class: 'notify-main' }, h('span', { class: 'cell-strong' }, n.title), h('span', { class: 'cell-sub' }, n.detail)),
                  pill(LABEL[n.kind] ?? n.kind, TONE[n.kind] ?? 'neutral'),
                  h('span', { class: 'notify-when' }, n.at ? new Date(n.at).toLocaleDateString() : ''),
                ),
              ),
            )
          : h('p', { class: 'cell-sub' }, 'Nothing waiting.'),
      );
    } catch (error) {
      slot.replaceChildren(banner('error', error.message));
    }
  };

  await load();

  root.replaceChildren(
    h(
      'div',
      {},
      h(
        'div',
        { class: 'page-head' },
        h(
          'div',
          {},
          h('h1', {}, 'Notifications'),
          h(
            'p',
            { class: 'sub' },
            profile.role === 'sales_rep'
              ? 'Updates about your requests.'
              : 'Requests and reconciliations that need you.',
          ),
        ),
      ),
      h('div', { class: 'panel' }, slot),
    ),
  );
}
