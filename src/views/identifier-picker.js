// Picker: From/To range, a searchable stock list, and the batch file.
import { h, icon } from '../ui.js';
import { readBatchFile } from './batch-file.js';

const digits = (v) => String(v ?? '').replace(/\D/g, '');

/**
 * Cards in hand, three ways:
 *   range  — From / To
 *   pick   — search the stock you hold and tick the rows
 *   file   — batch file
 *
 * `search` supplies { fetch(term) } when the caller can search real stock.
 */
export function identifierPicker({
  rangeLabel = 'How many',
  onChange = null,
  search = null,
} = {}) {
  // The batch file comes first: that is how deliveries actually arrive.
  const modes = [
    ['file', 'Batch file'],
    ['range', 'From / To'],
    ...(search ? [['pick', 'Search stock']] : []),
  ];

  const chips = h(
    'div',
    { class: 'seg-chips', role: 'tablist' },
    ...modes.map(([value, label], index) =>
      h(
        'button',
        {
          type: 'button',
          class: 'chip' + (index === 0 ? ' active' : ''),
          dataset: { mode: value },
          onclick: () => select(value),
        },
        label,
      ),
    ),
  );

  // ---------------------------------------------------------------- range --
  const from = h('input', {
    type: 'text',
    placeholder: '89252637900008241609',
    inputmode: 'numeric',
    class: 'mono-input',
  });
  const to = h('input', {
    type: 'text',
    placeholder: '89252637900008241658',
    inputmode: 'numeric',
    class: 'mono-input',
  });
  const rangeHint = h('div', { class: 'hint', style: { marginTop: '8px' } }, 'Enter the first and last card.');
  const rangeBox = h(
    'div',
    {},
    h('div', { class: 'field-row' },
      h('label', { class: 'field' }, h('span', {}, 'From'), from),
      h('label', { class: 'field' }, h('span', {}, 'To'), to),
    ),
    rangeHint,
  );

  // ----------------------------------------------------------------- pick --
  const query = h('input', {
    type: 'search',
    placeholder: 'Type an ICCID or IMSI…',
    class: 'mono-input',
  });
  const results = h('div', { class: 'pick-list' });
  const pager = h('div', { class: 'pick-pager' });
  const pickHint = h('div', { class: 'hint', style: { marginTop: '8px' } }, 'Type to find a card you hold.');
  const chosen = new Set();
  const pickBox = h(
    'div',
    {},
    h('div', { class: 'search' }, icon('search', 15, 'ico', true), query),
    pickHint,
    results,
    pager,
  );

  // ----------------------------------------------------------------- file --
  const file = h('input', { type: 'file', accept: '.csv,.txt,.xlsx' });
  const fileNote = h('div', { class: 'hint', style: { marginTop: '8px' } }, '');
  const fileBox = h('div', {}, file, fileNote);
  let fileIds = [];
  let filePairs = [];

  // --------------------------------------------------------------- state ---
  let mode = 'range';

  const boxes = { range: rangeBox, pick: pickBox, file: fileBox };

  function select(next) {
    mode = next;
    for (const [key, box] of Object.entries(boxes)) box.style.display = key === next ? '' : 'none';
    for (const chip of chips.children) {
      chip.classList.toggle('active', chip.dataset.mode === next);
    }
    // Opening the stock list shows the first page immediately.
    if (next === 'pick') runSearch();
    notify();
  }

  const rangeIds = () => {
    const a = digits(from.value);
    const b = digits(to.value);
    if (!a) return [];
    // Typing only From is treated as a single card; typing To makes a range.
    const end = b || a;
    if (BigInt(end) < BigInt(a)) return [];
    const width = a.length;
    const out = [];
    for (let v = BigInt(a); v <= BigInt(end) && out.length < 5000; v += 1n) {
      out.push(v.toString().padStart(width, '0'));
    }
    return out;
  };

  const collect = () => {
    if (mode === 'file') return fileIds;
    if (mode === 'pick') return [...chosen];
    return rangeIds();
  };

  const collectPairs = () => (mode === 'file' ? filePairs : []);

  function notify() {
    if (mode === 'range') {
      const ids = rangeIds();
      rangeHint.textContent = ids.length
        ? `${ids.length} card(s) · ${ids[0]}${ids.length > 1 ? ' → ' + ids[ids.length - 1] : ''}`
        : 'Enter the first and last card.';
    }
    onChange?.(collect());
  }

  from.addEventListener('input', notify);
  to.addEventListener('input', notify);

  // The list opens with the first page, so nothing has to be typed to start.
  const PAGE_SIZE = 10;
  let timer = 0;
  let page = 0;
  let total = 0;
  let lastTerm = '';


  const drawPager = () => {
    const pages = Math.max(1, Math.ceil(total / PAGE_SIZE));
    pager.replaceChildren(
      h(
        'button',
        {
          class: 'btn secondary sm',
          type: 'button',
          disabled: page === 0,
          onclick: () => {
            page -= 1;
            runSearch();
          },
        },
        '‹ Prev',
      ),
      h('span', { class: 'hint' }, `page ${page + 1} of ${pages} · ${total} card(s)`),
      h(
        'button',
        {
          class: 'btn secondary sm',
          type: 'button',
          disabled: page >= pages - 1,
          onclick: () => {
            page += 1;
            runSearch();
          },
        },
        'Next ›',
      ),
    );
  };

  const runSearch = async () => {
    if (!search) return;
    const term = digits(query.value);
    if (term !== lastTerm) {
      lastTerm = term;
      page = 0;
    }
    pickHint.textContent = 'Loading…';
    try {
      const result = await search.fetch(term, page, PAGE_SIZE);
      const rows = result.rows ?? [];
      total = Number(result.total ?? rows.length);

      pickHint.textContent = total
        ? `${total} card(s) in your stock${term ? ' matching ' + term : ''} · ${chosen.size} selected`
        : term
          ? 'No card in your stock matches that.'
          : 'You are not holding any cards yet.';

      results.replaceChildren(
        ...rows.map((row) =>
          h(
            'label',
            { class: 'pick-row' },
            h('input', {
              type: 'checkbox',
              checked: chosen.has(row.iccid || row.imsi),
              onchange: (event) => {
                const key = row.iccid || row.imsi;
                if (event.target.checked) chosen.add(key);
                else chosen.delete(key);
                pickHint.textContent = `${total} card(s) · ${chosen.size} selected`;
                notify();
              },
            }),
            h('span', { class: 'mono' }, row.iccid ?? row.imsi),
            h('span', { class: 'cell-sub' }, row.imsi && row.iccid ? row.imsi : ''),
          ),
        ),
      );

      drawPager();
      pager.style.display = total > PAGE_SIZE ? '' : 'none';
    } catch (error) {
      pickHint.textContent = error.message;
    }
  };

  query.addEventListener('input', () => {
    window.clearTimeout(timer);
    timer = window.setTimeout(runSearch, 220);
  });

  file.addEventListener('change', async () => {
    const picked = file.files?.[0];
    if (!picked) return;
    fileIds = [];
    filePairs = [];
    fileNote.textContent = 'Reading…';
    try {
      const parsed = await readBatchFile(picked);
      fileIds = parsed.ids;
      filePairs = parsed.pairs;
      const dupNote = parsed.duplicates
        ? ` · ${parsed.duplicates} duplicate row(s) ignored`
        : '';
      fileNote.textContent = parsed.pairs.length
        ? `${parsed.ids.length} card(s) · ${parsed.pairs.length} with IMSI and ICCID${dupNote}`
        : `${parsed.ids.length} card(s) read${dupNote}`;
      notify();
    } catch (error) {
      fileNote.textContent = 'Could not read that file: ' + error.message;
    }
  });

  select('file');

  return {
    el: h('div', {}, chips, h('div', { style: { marginTop: '14px' } }, rangeBox, pickBox, fileBox)),
    collect,
    collectPairs,
    reset: () => {
      chosen.clear();
      query.value = '';
      results.replaceChildren();
    },
  };
}
