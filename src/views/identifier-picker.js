import { h } from '../ui.js';

const digits = (v) => String(v ?? '').replace(/\D/g, '');

/**
 * The three ways a leader has cards in hand: a range, a typed list, or a file.
 * Shared by Load and Assign so both speak the same language.
 */
export function identifierPicker({
  prefixDefault = '892526379',
  rangeLabel = 'How many',
  onChange = null,
} = {}) {
  const mode = h(
    'select',
    {},
    h('option', { value: 'range' }, 'Range — first card + how many'),
    h('option', { value: 'type' }, 'Type or paste identifiers'),
    h('option', { value: 'file' }, 'Batch file (.xlsx / .csv)'),
  );

  const first = h('input', {
    type: 'text',
    placeholder: '89252637900008241609',
    inputmode: 'numeric',
  });
  const count = h('input', { type: 'number', min: '1', step: '1', value: '50' });
  const rangeHint = h('div', { class: 'hint', style: { marginTop: '6px' } }, '');
  const rangeBox = h(
    'div',
    {},
    h('label', { class: 'field' }, h('span', {}, 'First card'), first),
    h('label', { class: 'field', style: { marginTop: '10px' } }, h('span', {}, rangeLabel), count),
    rangeHint,
  );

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

  const file = h('input', { type: 'file', accept: '.csv,.txt,.xlsx' });
  const fileNote = h('div', { class: 'hint', style: { marginTop: '6px' } }, '');
  const fileBox = h('div', { style: { display: 'none' } }, file, fileNote);
  let fileIds = [];

  const sync = () => {
    rangeBox.style.display = mode.value === 'range' ? '' : 'none';
    typeBox.style.display = mode.value === 'type' ? '' : 'none';
    fileBox.style.display = mode.value === 'file' ? '' : 'none';
    updateHint();
  };

  const rangeIds = () => {
    const a = digits(first.value);
    const n = Number(count.value) || 0;
    if (!a || n < 1) return [];
    const out = [];
    const start = BigInt(a);
    for (let i = 0; i < n; i += 1) out.push((start + BigInt(i)).toString().padStart(a.length, '0'));
    return out;
  };

  function updateHint() {
    if (mode.value === 'range') {
      const ids = rangeIds();
      rangeHint.textContent = ids.length
        ? `${ids.length} card(s) · ${ids[0]} → ${ids[ids.length - 1]}`
        : 'Enter the first card and the quantity.';
    }
    onChange?.(collect());
  }

  first.addEventListener('input', updateHint);
  count.addEventListener('input', updateHint);
  mode.addEventListener('change', sync);

  file.addEventListener('change', async () => {
    const picked = file.files?.[0];
    if (!picked) return;
    fileIds = [];
    fileNote.textContent = 'Reading…';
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
      fileNote.textContent = `${fileIds.length} identifier(s) read.`;
      onChange?.(collect());
    } catch (error) {
      fileNote.textContent = 'Could not read that file: ' + error.message;
    }
  });

  const collect = () => {
    if (mode.value === 'file') return fileIds;
    if (mode.value === 'range') return rangeIds();

    const head = digits(prefix.value);
    return text.value
      .split(/[\s,;]+/)
      .map(digits)
      .filter(Boolean)
      // A short tail is completed with the shared start, which is the point of it.
      .map((v) => (v.length >= 18 ? v : head + v));
  };

  sync();

  return {
    el: h(
      'div',
      {},
      h('label', { class: 'field' }, h('span', {}, 'How do you have the cards?'), mode),
      h('div', { style: { marginTop: '12px' } }, rangeBox, typeBox, fileBox),
    ),
    collect,
  };
}
