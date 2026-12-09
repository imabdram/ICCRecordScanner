import { banner, card, h, mount, roleName, skeletonPanel, table } from '../ui.js';
import { requestsPanel } from './inventory-requests.js';
import {
  fetchStockByOutlet,
  fetchStockByRep,
  fetchStockUnassigned,
  fetchHeldStock,
  fetchUsers,
  issueStock,
  receiveStock,
} from '../data.js';

const num = (v) => (v === undefined || v === null ? '—' : String(v));

/** Tab strip reused from the other reports. */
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

  let tab = 'balances';
  let reps = [];
  let outlets = [];
  let unassigned = [];
  let users = [];
  let loadError = null;

  const bodySlot = h('div', {});
  const cardsSlot = h('div', { class: 'cards' });
  const statusSlot = h('div', {});

  async function load() {
    statusSlot.replaceChildren();
    loadError = null;
    try {
      [reps, outlets, unassigned, users] = await Promise.all([
        fetchStockByRep().catch(() => []),
        fetchStockByOutlet().catch(() => []),
        fetchStockUnassigned().catch(() => []),
        fetchUsers().catch(() => []),
      ]);
    } catch (error) {
      loadError = error;
      statusSlot.replaceChildren(banner('error', error.message));
    }
  }

  function drawCards() {
    const issued = reps.reduce((s, r) => s + Number(r.issued ?? 0), 0);
    const registered = reps.reduce((s, r) => s + Number(r.registered ?? 0), 0);
    const remaining = reps.reduce((s, r) => s + Number(r.remaining ?? 0), 0);

    cardsSlot.replaceChildren(
      card('Issued to reps', num(issued), { accent: 'accent-red' }),
      card('Registered', num(registered), { accent: 'accent-green' }),
      card('Remaining', num(remaining)),
      card('Unassigned scans', num(unassigned.length), {
        foot: 'registered cards not issued to the scanner',
      }),
    );
  }

  function balancesView() {
    return table(
      [
        { label: 'Sales rep', value: (r) => h('span', { class: 'cell-strong' }, r.full_name || r.username) },
        { label: 'Outlet', value: (r) => r.outlet_name ?? '—' },
        { label: 'Region', value: (r) => r.region_name ?? '—' },
        { label: 'Issued', value: (r) => num(r.issued) },
        { label: 'Registered', value: (r) => num(r.registered) },
        {
          label: 'Remaining',
          value: (r) =>
            h(
              'span',
              {
                class: 'cell-strong',
                style: { color: Number(r.remaining ?? 0) > 0 ? 'var(--ink)' : 'var(--muted)' },
              },
              num(r.remaining),
            ),
        },
      ],
      reps,
      'No cards issued yet. Receive a delivery, then issue to a supervisor or team leader.',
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
    return table(
      [
        { label: 'ICCID', value: (r) => h('span', { class: 'cell-strong' }, r.iccid) },
        { label: 'Scanned by', value: (r) => r.sales_rep_name ?? '—' },
        { label: 'Card status', value: (r) => r.unit_status ?? 'never issued' },
        {
          label: 'When',
          value: (r) => (r.created_at ? new Date(r.created_at).toLocaleString() : '—'),
        },
      ],
      unassigned,
      'Nothing to reconcile — every scanned card was issued to the rep who scanned it.',
    );
  }

  function issueView() {
    // Only people this caller may actually issue to, so the list cannot lead to
    // a refusal: a team leader sees his own reps, a supervisor their leaders and
    // reps, an admin everyone active.
    const candidates = users.filter((u) => {
      if (!u.active) return false;
      if (profile.role === 'admin') return u.role === 'sales_rep' || u.role === 'team_leader';
      if (profile.role === 'supervisor') return u.role === 'sales_rep' || u.role === 'team_leader';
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

    const qty = h('input', { type: 'number', min: '1', step: '1', value: '10' });
    const reason = h('input', { type: 'text', placeholder: 'e.g. weekly allocation' });
    const submit = h('button', { class: 'btn', type: 'submit' }, 'Issue cards');
    const result = h('div', {});
    const preview = h('div', { class: 'hint', style: { marginTop: '8px' } }, 'Checking your stock…');

    let held = [];
    const refreshHeld = async () => {
      if (!profile.user_id) return;
      held = await fetchHeldStock(profile.user_id).catch(() => []);
      qty.max = String(Math.max(held.length, 1));
      preview.textContent = held.length
        ? `You hold ${held.length} card(s) · first ${ident(held[0])} · last ${ident(held[held.length - 1])}`
        : 'You hold no cards yet — request stock first.';
      updatePreview();
    };

    const ident = (unit) => unit.iccid ?? unit.imsi ?? '—';

    const updatePreview = () => {
      window.clearTimeout(updatePreview.timer);
      updatePreview.timer = window.setTimeout(() => {
        const n = Math.min(Number(qty.value) || 0, held.length);
        if (!n) {
          preview.textContent = held.length
            ? `You hold ${held.length} card(s). Pick how many to issue.`
            : 'You hold no cards yet — request stock first.';
          return;
        }
        preview.textContent =
          `Will issue ${n} card(s): ${ident(held[0])} → ${ident(held[n - 1])}` +
          (n < held.length ? ` (of ${held.length} held)` : '');
      }, 120);
    };

    qty.addEventListener('input', updatePreview);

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
          const n = Number(qty.value);
          if (!Number.isFinite(n) || n < 1) {
            result.replaceChildren(banner('error', 'Quantity must be at least 1.'));
            return;
          }
          submit.disabled = true;
          try {
            const issued = await issueStock(person.value, n, reason.value.trim() || null);
            result.replaceChildren(
              banner(
                'ok',
                issued === n
                  ? `Issued ${issued} card(s).`
                  : `Only ${issued} of ${n} available — issued what was there.`,
              ),
            );
            await load();
            drawCards();
            await refreshHeld();
          } catch (error) {
            result.replaceChildren(banner('error', error.message));
          } finally {
            submit.disabled = false;
          }
        },
      },
      h('label', { class: 'field' }, h('span', {}, 'Issue to'), person),
      h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'How many'), qty),
      h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'Reason (optional)'), reason),
      preview,
      h('div', { style: { marginTop: '16px' } }, submit),
      h('div', { style: { marginTop: '12px' } }, result),
    );

    refreshHeld();

    return h(
      'div',
      { class: 'panel', style: { maxWidth: '560px' } },
      h('h2', { style: { margin: '0 0 4px', fontSize: '16px' } }, 'Issue cards'),
      h(
        'p',
        { class: 'sub', style: { margin: '0 0 14px' } },
        profile.role === 'team_leader'
          ? 'Cards come from your own holding and go only to reps in your team.'
          : 'Cards come from your own holding; an administrator draws from the warehouse.',
      ),
      form,
    );
  }

  function receiveView() {
    const kind = h(
      'select',
      {},
      h('option', { value: 'iccid' }, 'ICCID (starts 89…)'),
      h('option', { value: 'imsi' }, 'IMSI (e.g. 63790001057985)'),
    );
    const code = h('input', { type: 'text', placeholder: 'AMT-2026-12-001' });
    const from = h('input', { type: 'text', placeholder: '89252637990000001000' });
    const to = h('input', { type: 'text', placeholder: '89252637990000001999' });
    const qty = h('input', { type: 'number', min: '1', step: '1', value: '1000' });
    const note = h('input', { type: 'text', placeholder: 'optional' });
    const submit = h('button', { class: 'btn', type: 'submit' }, 'Receive delivery');
    const result = h('div', {});

    const form = h(
      'form',
      {
        onsubmit: async (event) => {
          event.preventDefault();
          result.replaceChildren();
          submit.disabled = true;
          try {
            const made = await receiveStock(
              code.value.trim(),
              from.value.trim(),
              to.value.trim(),
              Number(qty.value),
              note.value.trim() || null,
              kind.value,
            );
            result.replaceChildren(banner('ok', `${made} card(s) added to stock.`));
            await load();
            drawCards();
          } catch (error) {
            result.replaceChildren(banner('error', error.message));
          } finally {
            submit.disabled = false;
          }
        },
      },
      h('label', { class: 'field' }, h('span', {}, 'Identifier'), kind),
      h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'Batch code'), code),
      h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'From'), from),
      h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'To'), to),
      h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'Quantity'), qty),
      h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'Note (optional)'), note),
      h('div', { style: { marginTop: '16px' } }, submit),
      h('div', { style: { marginTop: '12px' } }, result),
    );

    return h(
      'div',
      { class: 'panel', style: { maxWidth: '520px' } },
      h('h2', { style: { margin: '0 0 4px', fontSize: '16px' } }, 'Receive a delivery'),
      h(
        'p',
        { class: 'sub', style: { margin: '0 0 14px' } },
        'One row is created per card, so every card can be traced. A range of 200 numbers is 200 cards.',
      ),
      form,
    );
  }

  const entries = [
    ['balances', 'Rep balances', balancesView],
    ['outlets', 'By outlet', outletsView],
    ['unassigned', 'Reconciliation', unassignedView],
  ];
  if (canIssue) entries.push(['issue', 'Issue cards', issueView]);
  if (isAdmin) entries.push(['receive', 'Receive', receiveView]);
  if (canIssue) entries.push(['requests', 'Requests', () => requestsPanel({ profile, onChanged: load })]);

  function draw() {
    statusSlot.replaceChildren();
    bodySlot.replaceChildren(entries.find(([k]) => k === tab)?.[2]() ?? balancesView());
  }

  await load();
  drawCards();

  mount(
    root,
    h(
      'div',
      {},
      h(
        'div',
        { class: 'page-head' },
        h(
          'div',
          {},
          h('h1', {}, 'Inventory'),
          h('p', { class: 'sub' }, `SIM cards per rep and outlet · you are ${roleName(profile.role)}`),
        ),
      ),
      cardsSlot,
      h(
        'div',
        { class: 'panel' },
        tabs(entries.map(([k, label]) => [k, label]), tab, (value) => {
          tab = value;
          drawCards();
          draw();
          const strip = root.querySelector('.segment');
          if (strip) {
            for (const button of strip.children) {
              button.classList.toggle('active', button.textContent === entries.find(([k]) => k === value)?.[1]);
            }
          }
        }),
        statusSlot,
        bodySlot,
      ),
    ),
  );

  if (loadError) statusSlot.replaceChildren(banner('error', loadError.message));
  draw();
}
