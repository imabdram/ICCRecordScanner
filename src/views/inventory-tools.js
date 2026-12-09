import { banner, h, icon, table } from '../ui.js';
import { fetchUnitHistory, pairStockUnits, writeOffStock } from '../data.js';

const digits = (v) => String(v ?? '').replace(/\D/g, '');

/** Parse "imsi,iccid" or "imsi<TAB>iccid" lines. */
export function parsePairs(text) {
  const out = [];
  for (const raw of String(text ?? '').split(/\r?\n/)) {
    const line = raw.trim();
    if (!line) continue;
    const parts = line.split(/[,;\t|]+/).map(digits).filter(Boolean);
    if (parts.length < 2) continue;
    const imsi = parts.find((p) => p.length <= 17);
    const iccid = parts.find((p) => p.length >= 18);
    if (imsi && iccid) out.push({ imsi, iccid });
  }
  return out;
}

/** Pair IMSIs with their printed ICCIDs in bulk. */
export function pairPanel({ onChanged }) {
  const text = h('textarea', {
    rows: '10',
    placeholder: 'One pair per line: IMSI, ICCID\n63790001057985,89252637990000001234\n63790001057986,89252637990000001235',
    style: { fontFamily: 'ui-monospace, Menlo, Consolas, monospace' },
  });
  const preview = h('div', { class: 'hint', style: { marginTop: '6px' } }, 'Nothing entered yet.');
  const submit = h('button', { class: 'btn', type: 'submit' }, 'Pair these cards');
  const result = h('div', { style: { marginTop: '12px' } });

  const update = () => {
    const pairs = parsePairs(text.value);
    preview.textContent = pairs.length
      ? `${pairs.length} pair(s) · first ${pairs[0].imsi} → ${pairs[0].iccid}`
      : 'Nothing entered yet.';
  };
  text.addEventListener('input', update);

  const form = h(
    'form',
    {
      onsubmit: async (event) => {
        event.preventDefault();
        result.replaceChildren();
        const pairs = parsePairs(text.value);
        if (!pairs.length) {
          result.replaceChildren(banner('error', 'Add at least one "IMSI, ICCID" line.'));
          return;
        }
        submit.disabled = true;
        try {
          const out = await pairStockUnits(pairs);
          const lines = [`${out.paired} card(s) paired.`];
          if (out.missing?.length) lines.push(`${out.missing.length} IMSI not found.`);
          if (out.conflict?.length) lines.push(`${out.conflict.length} refused (already used).`);
          if (out.invalid?.length) lines.push(`${out.invalid.length} invalid line(s).`);
          result.replaceChildren(
            banner(out.paired && !out.missing?.length && !out.conflict?.length && !out.invalid?.length ? 'ok' : 'error', lines.join(' ')),
          );
          if (out.paired) {
            text.value = '';
            update();
            onChanged?.();
          }
        } catch (error) {
          result.replaceChildren(banner('error', error.message));
        } finally {
          submit.disabled = false;
        }
      },
    },
    h('label', { class: 'field' }, h('span', {}, 'IMSI → ICCID pairs'), text),
    preview,
    h('div', { style: { marginTop: '14px' } }, submit),
    result,
  );

  return h(
    'div',
    { class: 'panel', style: { maxWidth: '620px' } },
    h('h2', { style: { margin: '0 0 4px', fontSize: '16px' } }, 'Pair IMSI with ICCID'),
    h(
      'p',
      { class: 'sub', style: { margin: '0 0 14px' } },
      'Cards received by IMSI need their printed ICCID so a rep can scan them. Paste the whole list at once.',
    ),
    form,
  );
}

/** Take lost, damaged or returned cards out of circulation. */
export function writeOffPanel({ onChanged }) {
  const text = h('textarea', {
    rows: '6',
    placeholder: 'One ICCID or IMSI per line',
    style: { fontFamily: 'ui-monospace, Menlo, Consolas, monospace' },
  });
  const status = h(
    'select',
    {},
    h('option', { value: 'damaged' }, 'Damaged'),
    h('option', { value: 'returned' }, 'Returned to stock'),
  );
  const reason = h('input', { type: 'text', placeholder: 'e.g. cracked in transit' });
  const submit = h('button', { class: 'btn', type: 'submit' }, 'Write off');
  const result = h('div', { style: { marginTop: '12px' } });

  const form = h(
    'form',
    {
      onsubmit: async (event) => {
        event.preventDefault();
        result.replaceChildren();
        const ids = text.value.split(/[\s,;]+/).map(digits).filter(Boolean);
        if (!ids.length) {
          result.replaceChildren(banner('error', 'Enter at least one card.'));
          return;
        }
        if (!reason.value.trim()) {
          result.replaceChildren(banner('error', 'A reason is required.'));
          return;
        }
        submit.disabled = true;
        try {
          const out = await writeOffStock(ids, status.value, reason.value.trim());
          const lines = [`${out.written_off} card(s) written off.`];
          if (out.missing?.length) lines.push(`${out.missing.length} not found.`);
          if (out.not_yours?.length) lines.push(`${out.not_yours.length} not yours.`);
          if (out.not_allowed?.length) lines.push(`${out.not_allowed.length} cannot be written off.`);
          result.replaceChildren(banner(out.written_off ? 'ok' : 'error', lines.join(' ')));
          if (out.written_off) {
            text.value = '';
            reason.value = '';
            onChanged?.();
          }
        } catch (error) {
          result.replaceChildren(banner('error', error.message));
        } finally {
          submit.disabled = false;
        }
      },
    },
    h('label', { class: 'field' }, h('span', {}, 'Cards'), text),
    h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'Outcome'), status),
    h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'Reason'), reason),
    h('div', { style: { marginTop: '14px' } }, submit),
    result,
  );

  return h(
    'div',
    { class: 'panel', style: { maxWidth: '560px' } },
    h('h2', { style: { margin: '0 0 4px', fontSize: '16px' } }, 'Write off cards'),
    h(
      'p',
      { class: 'sub', style: { margin: '0 0 14px' } },
      'Damaged or returned cards leave the count, and the reason stays in the history.',
    ),
    form,
  );
}

/** The life of one card: received, issued, assigned, registered, written off. */
export function historyPanel() {
  const term = h('input', { type: 'search', placeholder: 'ICCID or IMSI…' });
  const slot = h('div', {});
  const status = h('div', {});

  const search = async () => {
    status.replaceChildren();
    const q = digits(term.value);
    if (q.length < 6) {
      slot.replaceChildren(h('p', { class: 'sub' }, 'Type at least 6 digits of an ICCID or IMSI.'));
      return;
    }
    slot.replaceChildren(h('p', { class: 'sub' }, 'Searching…'));
    try {
      const rows = await fetchUnitHistory(q);
      slot.replaceChildren(
        table(
          [
            { label: 'When', value: (r) => new Date(r.created_at).toLocaleString() },
            { label: 'ICCID', value: (r) => r.iccid ?? '—' },
            { label: 'IMSI', value: (r) => r.imsi ?? '—' },
            { label: 'From', value: (r) => r.from_name ?? r.from_status ?? '—' },
            { label: 'To', value: (r) => r.to_name ?? r.to_status ?? '—' },
            { label: 'By', value: (r) => r.actor_name ?? '—' },
            { label: 'Reason', value: (r) => r.reason ?? '' },
          ],
          rows,
          'No movements for that card.',
        ),
      );
    } catch (error) {
      status.replaceChildren(banner('error', error.message));
      slot.replaceChildren();
    }
  };

  term.addEventListener('input', () => {
    window.clearTimeout(search.timer);
    search.timer = window.setTimeout(search, 250);
  });

  return h(
    'div',
    { class: 'panel' },
    h('h2', { style: { margin: '0 0 4px', fontSize: '16px' } }, 'Card history'),
    h(
      'p',
      { class: 'sub', style: { margin: '0 0 12px' } },
      'Everything that happened to one card, in order.',
    ),
    h('div', { class: 'toolbar' }, h('div', { class: 'search' }, icon('search', 16, 'ico', true), term)),
    status,
    slot,
  );
}
