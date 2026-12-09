import { banner, card, h, mount, roleName, rolePill, skeletonPanel, table } from '../ui.js';
import { assignPanel } from './inventory-assign.js';
import { requestsPanel } from './inventory-requests.js';
import { deriveIccid } from '../iccid.js';
import { historyPanel, writeOffPanel } from './inventory-tools.js';
import {
  fetchStockAssignments,
  fetchStockByOutlet,
  fetchStockByRep,
  fetchStockUnassigned,
  fetchUsers,
  issueStock,
  issueStockByIdentifiers,
  pairStockUnits,
  receiveStock,
  receiveStockList,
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
  const canRequest = profile.role === 'team_leader';
  // Requests are paused: a team leader receives stock himself for now. Flip this
  // back to true to restore the approve-before-stock workflow.
  const STOCK_REQUESTS_ENABLED = false;

  let tab = 'load';
  let reps = [];
  let outlets = [];
  let unassigned = [];
  let assignments = [];
  let users = [];
  let loadError = null;

  const bodySlot = h('div', {});
  const cardsSlot = h('div', { class: 'cards' });
  const statusSlot = h('div', {});

  /** Fail fast: a request that never settles used to leave the page blank. */
  const withDeadline = (label, promise, ms = 12000) =>
    Promise.race([
      promise,
      new Promise((_, reject) =>
        window.setTimeout(() => reject(new Error(`${label} did not answer within ${ms / 1000}s`)), ms),
      ),
    ]);

  async function load() {
    statusSlot.replaceChildren();
    loadError = null;
    const started = Date.now();
    try {
      [reps, outlets, unassigned, assignments, users] = await Promise.all([
        withDeadline('stock by rep', fetchStockByRep()).catch(() => []),
        withDeadline('stock by outlet', fetchStockByOutlet()).catch(() => []),
        withDeadline('reconciliation', fetchStockUnassigned()).catch(() => []),
        withDeadline('assignments', fetchStockAssignments()).catch(() => []),
        withDeadline('users', fetchUsers()).catch(() => []),
      ]);
    } catch (error) {
      loadError = error;
      statusSlot.replaceChildren(banner('error', error.message));
    } finally {
      // A quiet note when the data arrives late, so "empty" is never a mystery.
      if (Date.now() - started > 4000 && !loadError) {
        statusSlot.replaceChildren(
          banner('ok', `Loaded in ${Math.round((Date.now() - started) / 1000)}s — the queries are slow.`),
        );
      }
    }
  }

  function drawCards() {
    const issued = reps.reduce((s, r) => s + Number(r.issued ?? 0), 0);
    const registered = reps.reduce((s, r) => s + Number(r.registered ?? 0), 0);
    const remaining = reps.reduce((s, r) => s + Number(r.remaining ?? 0), 0);

    // A team leader cares first about what he still holds: cards approved to him
    // that no rep has been given yet.
    const mine = reps.find((r) => r.user_id === profile.user_id);
    const myBalance = Number(mine?.remaining ?? 0);

    cardsSlot.replaceChildren(
      profile.role === 'team_leader'
        ? card('Your unassigned cards', num(myBalance), {
            accent: 'accent-red',
            foot: 'held by you, not given to a rep yet',
          })
        : null,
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
      reps,
      'No cards issued yet. Receive a delivery, then issue to a supervisor or team leader.',
    );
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
        .map((digits) => (digits.length >= 18 ? digits : head + digits));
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
            result.replaceChildren(banner('error', error.message));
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

  function receiveView() {
    const kind = h(
      'select',
      {},
      h('option', { value: 'iccid' }, 'ICCID (starts 89…)'),
      h('option', { value: 'imsi' }, 'IMSI (e.g. 637900000824160)'),
    );
    // The day-to-day case: "here is the first card, I have 200 of them".
    const first = h('input', {
      type: 'text',
      placeholder: '89252637900008241609',
      inputmode: 'numeric',
      style: { fontFamily: 'ui-monospace, Menlo, Consolas, monospace' },
    });
    const count = h('input', { type: 'number', min: '1', step: '1', value: '50' });
    const computed = h('div', { class: 'hint', style: { marginTop: '6px' } }, 'Enter the first card and the quantity.');
    const list = h('textarea', {
      rows: '6',
      placeholder: '…or paste any identifiers, one per line',
      style: { display: 'none', fontFamily: 'ui-monospace, Menlo, Consolas, monospace' },
    });

    const submit = h('button', { class: 'btn', type: 'submit' }, 'Load cards');
    const result = h('div', { style: { marginTop: '12px' } });

    const numeric = (v) => String(v ?? '').replace(/\D/g, '');

    const range = () => {
      const a = numeric(first.value);
      const n = Number(count.value) || 0;
      if (!/^\d+$/.test(a) || a.length < 6 || n < 1) return null;
      const startN = BigInt(a);
      const endN = startN + BigInt(n - 1);
      const end = endN.toString().padStart(a.length, '0');
      return { from: a, to: end, count: n };
    };

    const updateHint = () => {
      const r = range();
      computed.textContent = r
        ? `${r.count} card(s) · ${r.from} → ${r.to}`
        : 'Enter the first card and the quantity.';
    };
    first.addEventListener('input', updateHint);
    count.addEventListener('input', updateHint);

    const form = h(
      'form',
      {
        onsubmit: async (event) => {
          event.preventDefault();
          result.replaceChildren();
          submit.disabled = true;
          const code = 'B-' + new Date().toISOString().slice(0, 19).replace(/[:T-]/g, '');

          try {
            let made = 0;
            const pasted = list.value
              .split(/[\s,;]+/)
              .map(numeric)
              .filter(Boolean);

            if (pasted.length) {
              made = await receiveStockList(code, kind.value, pasted);
              if (kind.value === 'imsi') {
                const pairs = pasted
                  .map((imsi) => {
                    const iccid = deriveIccid(imsi);
                    return iccid ? { imsi, iccid } : null;
                  })
                  .filter(Boolean);
                if (pairs.length) await pairStockUnits(pairs).catch(() => null);
              }
            } else {
              const r = range();
              if (!r) {
                result.replaceChildren(banner('error', 'Enter the first card and how many.'));
                submit.disabled = false;
                return;
              }
              made = await receiveStock(code, r.from, r.to, r.count, null, kind.value);
            }

            result.replaceChildren(banner('ok', `${made} card(s) loaded into your stock.`));
            first.value = '';
            list.value = '';
            updateHint();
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
      h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'First card'), first),
      h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'How many'), count),
      computed,
      h('div', { style: { marginTop: '14px' } }, list),
      h('div', { style: { marginTop: '14px' } }, submit),
      result,
    );

    return h(
      'div',
      { class: 'panel', style: { maxWidth: '560px' } },
      h('h2', { style: { margin: '0 0 4px', fontSize: '16px' } }, 'Load cards'),
      h(
        'p',
        { class: 'sub', style: { margin: '0 0 14px' } },
        'Give the first card and how many, or paste a list. IMSI batches get their ICCID derived automatically.',
      ),
      form,
    );
  }

  const requestsEntry = ['requests', 'Requests', () => requestsPanel({ profile, onChanged: load })];

  // Two steps for the daily job, then the tools nobody touches every day.
  const entries = [];
  if (canIssue) entries.push(['load', 'Load', receiveView]);
  if (canIssue) {
    entries.push([
      'assign',
      'Assign',
      () =>
        assignPanel({
          profile,
          onChanged: async () => {
            await load();
            drawCards();
          },
        }),
    ]);
  }
  entries.push(['unassigned', 'Reconciliation', unassignedView]);
  if (canIssue) entries.push(['writeoff', 'Write off', () => writeOffPanel({ onChanged: load })]);
  entries.push(['history', 'Card history', historyPanel]);
  if (profile.role === 'admin' || profile.role === 'supervisor') {
    entries.push(['outlets', 'By outlet', outletsView]);
  }
  if (STOCK_REQUESTS_ENABLED && canRequest) entries.unshift(requestsEntry);
  if (STOCK_REQUESTS_ENABLED && canIssue && !canRequest) entries.push(requestsEntry);

  function draw() {
    statusSlot.replaceChildren();
    bodySlot.replaceChildren(entries.find(([k]) => k === tab)?.[2]() ?? balancesView());
  }

  try {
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
          h('div', {}, h('h1', {}, 'Inventory'),           h(
              'p',
              { class: 'sub' },
              canRequest
                ? 'Request stock, then hand cards to your team.'
                : 'SIM cards per rep and outlet.',
            ),),
        ),
        tabs(entries.map(([k, label]) => [k, label]), tab, (value) => {
          tab = value;
          draw();
          const strip = root.querySelector('.segment');
          if (strip) {
            for (const button of strip.children) {
              button.classList.toggle('active', button.textContent === entries.find(([k]) => k === value)?.[1]);
            }
          }
        }),
        cardsSlot,
        h('div', { class: 'panel' }, statusSlot, bodySlot),
      ),
    );

    if (loadError) statusSlot.replaceChildren(banner('error', loadError.message));
    draw();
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
  }
}
