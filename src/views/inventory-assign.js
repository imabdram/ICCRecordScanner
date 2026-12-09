import { banner, h, icon, mount, rolePill, table } from '../ui.js';
import {
  fetchRepStockHistory,
  fetchRepStockStats,
  issueStockByIdentifiers,
} from '../data.js';
import { deriveIccid } from '../iccid.js';

const num = (v) => (v === undefined || v === null ? '0' : String(v));
const digits = (v) => String(v ?? '').replace(/\D/g, '');

/** Minimal dialog, matching the rest of the app. */
function openModal({ title, subtitle, body }) {
  const dialog = h(
    'div',
    { class: 'modal', role: 'dialog', 'aria-modal': 'true' },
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

/**
 * Collect identifiers three ways, then hand them to one server call.
 * The caller only has to say what it has: a range, a typed list, or a file.
 */
function identifierPicker({ prefixDefault = '892526379' } = {}) {
  const mode = h(
    'select',
    {},
    h('option', { value: 'range' }, 'Range — first card + how many'),
    h('option', { value: 'type' }, 'Type / paste identifiers'),
    h('option', { value: 'file' }, 'Batch file (.xlsx / .csv)'),
  );

  // range
  const first = h('input', { type: 'text', placeholder: '89252637900008241609', inputmode: 'numeric' });
  const count = h('input', { type: 'number', min: '1', step: '1', value: '10' });
  const rangeBox = h(
    'div',
    {},
    h('label', { class: 'field' }, h('span', {}, 'First card'), first),
    h('label', { class: 'field', style: { marginTop: '10px' } }, h('span', {}, 'How many'), count),
  );

  // typed list, with the shared prefix filled in
  const prefix = h('input', {
    type: 'text',
    value: prefixDefault,
    inputmode: 'numeric',
    style: { maxWidth: '200px', fontFamily: 'ui-monospace, Menlo, Consolas, monospace' },
  });
  const text = h('textarea', {
    rows: '6',
    placeholder: 'Only the tail, e.g. 90000001234 — or a full ICCID / IMSI',
    style: { fontFamily: 'ui-monospace, Menlo, Consolas, monospace' },
  });
  const typeBox = h(
    'div',
    { style: { display: 'none' } },
    h('label', { class: 'field' }, h('span', {}, 'ICCID start (added to short lines)'), prefix),
    h('label', { class: 'field', style: { marginTop: '10px' } }, h('span', {}, 'Identifiers'), text),
  );

  // file
  const file = h('input', { type: 'file', accept: '.csv,.txt,.xlsx' });
  let fileIds = [];
  const fileBox = h('div', { style: { display: 'none' } }, file, h('div', { class: 'hint', id: 'file-note' }));

  const sync = () => {
    rangeBox.style.display = mode.value === 'range' ? '' : 'none';
    typeBox.style.display = mode.value === 'type' ? '' : 'none';
    fileBox.style.display = mode.value === 'file' ? '' : 'none';
  };
  mode.addEventListener('change', sync);
  sync();

  file.addEventListener('change', async () => {
    const picked = file.files?.[0];
    const note = fileBox.querySelector('#file-note');
    if (!picked) return;
    fileIds = [];
    try {
      let raw = '';
      if (/\.xlsx$/i.test(picked.name)) {
        const ExcelJS = (await import('exceljs')).default;
        const wb = new ExcelJS.Workbook();
        await wb.xlsx.load(await picked.arrayBuffer());
        const sheet = wb.worksheets[0];
        const parts = [];
        sheet.eachRow((row) => {
          const cells = row.values.slice(1).map(digits).filter(Boolean);
          if (cells.length) parts.push(cells.join(' '));
        });
        raw = parts.join('\n');
      } else {
        raw = await picked.text();
      }
      fileIds = raw.split(/[\s,;]+/).map(digits).filter((v) => v.length >= 6);
      note.textContent = `${fileIds.length} identifier(s) read from the file.`;
    } catch (error) {
      note.textContent = 'Could not read that file: ' + error.message;
    }
  });

  const collect = () => {
    if (mode.value === 'file') return fileIds;

    if (mode.value === 'range') {
      const a = digits(first.value);
      const n = Number(count.value) || 0;
      if (!a || n < 1) return [];
      const out = [];
      const start = BigInt(a);
      for (let i = 0; i < n; i += 1) out.push((start + BigInt(i)).toString().padStart(a.length, '0'));
      return out;
    }

    const head = digits(prefix.value);
    return text.value
      .split(/[\s,;]+/)
      .map(digits)
      .filter(Boolean)
      .map((v) => (v.length >= 18 || v.length <= 17 ? v : head + v))
      // a short numeric tail that is not an IMSI gets the ICCID prefix
      .map((v) => (v.length < 10 ? head + v : v));
  };

  const el = h(
    'div',
    {},
    h('label', { class: 'field' }, h('span', {}, 'How do you have the cards?'), mode),
    h('div', { style: { marginTop: '12px' } }, rangeBox, typeBox, fileBox),
  );

  return { el, collect };
}

/** Assign dialog: the same three ways in, then one server call. */
export function openAssignDialog({ rep, onDone }) {
  const picker = identifierPicker();
  const preview = h('div', { class: 'hint', style: { marginTop: '8px' } }, '');
  const feedback = h('div', { style: { marginTop: '10px' } });
  const submit = h('button', { class: 'btn', type: 'submit' }, 'Assign');

  const update = () => {
    const ids = picker.collect();
    preview.textContent = ids.length
      ? `${ids.length} card(s) · first ${ids[0]}`
      : 'Nothing selected yet.';
  };
  picker.el.addEventListener('input', update);
  picker.el.addEventListener('change', update);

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
            await onDone?.();
            update();
          }
        } catch (error) {
          feedback.replaceChildren(banner('error', error.message));
        } finally {
          submit.disabled = false;
        }
      },
    },
    picker.el,
    preview,
    h('div', { style: { marginTop: '14px' } }, submit),
    feedback,
  );

  const modal = openModal({
    title: `Assign cards to ${rep.full_name || rep.username}`,
    subtitle: `Holds ${num(rep.remaining)} · scanned ${num(rep.registered)}`,
    body: form,
  });
  return modal;
}

/** Rep detail: the numbers and the history behind them. */
export function openRepDetail({ rep }) {
  const body = h('div', {});

  const stats = h(
    'div',
    { class: 'cards', style: { marginBottom: '14px' } },
    h('div', { class: 'card' }, h('div', { class: 'card-label' }, 'Given'), h('div', { class: 'card-value' }, num(rep.given))),
    h('div', { class: 'card' }, h('div', { class: 'card-label' }, 'Remaining'), h('div', { class: 'card-value' }, num(rep.remaining))),
    h('div', { class: 'card' }, h('div', { class: 'card-label' }, 'Scanned'), h('div', { class: 'card-value' }, num(rep.registered))),
    h(
      'div',
      { class: 'card' },
      h('div', { class: 'card-label' }, 'Damaged / returned'),
      h('div', { class: 'card-value' }, `${num(rep.damaged)} / ${num(rep.returned)}`),
    ),
  );

  const historySlot = h('div', {}, h('p', { class: 'sub' }, 'Loading history…'));

  body.append(
    h('div', { class: 'sub', style: { marginBottom: '10px' } }, `${rep.outlet_name ?? '—'} · ${rep.region_name ?? '—'}`),
    stats,
    h('h3', { style: { margin: '4px 0 8px', fontSize: '14px' } }, 'History'),
    historySlot,
  );

  fetchRepStockHistory(rep.user_id)
    .then((rows) =>
      historySlot.replaceChildren(
        table(
          [
            { label: 'When', value: (r) => new Date(r.created_at).toLocaleString() },
            { label: 'ICCID', value: (r) => r.iccid ?? '—' },
            { label: 'IMSI', value: (r) => r.imsi ?? '—' },
            {
              label: 'Action',
              value: (r) =>
                r.to_status === 'registered'
                  ? 'scanned'
                  : r.to_status === 'damaged'
                    ? 'damaged'
                    : r.to_status === 'returned'
                      ? 'returned'
                      : r.from_user_id === rep.user_id
                        ? 'assigned out'
                        : 'assigned',
            },
            { label: 'By', value: (r) => r.actor_name ?? '—' },
          ],
          rows,
          'No movements yet.',
        ),
      ),
    )
    .catch((error) => historySlot.replaceChildren(banner('error', error.message)));

  return openModal({
    title: rep.full_name || rep.username,
    subtitle: `Given ${num(rep.held)} · remaining ${num(rep.remaining)} · scanned ${num(rep.registered)}`,
    body,
  });
}

/** The Assign tab: one row per rep, with an Assign button and a detail view. */
export async function assignPanel({ profile, onChanged }) {
  const slot = h('div', {});
  const status = h('div', {});
  let reps = [];

  const load = async () => {
    status.replaceChildren();
    try {
      reps = await fetchRepStockStats();
    } catch (error) {
      status.replaceChildren(banner('error', error.message));
      reps = [];
    }
    draw();
  };

  const draw = () => {
    slot.replaceChildren(
      table(
        [
          {
            label: 'Sales rep',
            value: (r) =>
              h(
                'button',
                {
                  class: 'link-btn',
                  type: 'button',
                  onclick: () => openRepDetail({ rep: r }),
                },
                h('span', { class: 'cell-strong' }, r.full_name || r.username),
              ),
          },
          { label: 'Outlet', value: (r) => r.outlet_name ?? '—' },
          { label: 'Given', value: (r) => num(r.given) },
          { label: 'Remaining', value: (r) => num(r.remaining) },
          { label: 'Scanned', value: (r) => num(r.registered) },
          { label: 'Damaged', value: (r) => num(r.damaged) },
          { label: 'Returned', value: (r) => num(r.returned) },
          {
            label: '',
            value: (r) =>
              h(
                'button',
                {
                  class: 'btn secondary sm',
                  type: 'button',
                  onclick: () =>
                    openAssignDialog({
                      rep: r,
                      onDone: async () => {
                        await load();
                        onChanged?.();
                      },
                    }),
                },
                'Assign',
              ),
          },
        ],
        reps,
        'No sales reps in your team yet.',
      ),
    );
  };

  await load();
  return h('div', {}, status, slot);
}
