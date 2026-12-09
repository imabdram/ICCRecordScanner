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
    h(
      'div',
      { style: { display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: '12px', marginTop: '8px' } },
      pickHint,
      h(
        'button',
        {
          class: 'btn ghost sm',
          type: 'button',
          onclick: () => {
            chosen.clear();
            results.querySelectorAll('input[type=checkbox]').forEach((c) => {
              c.checked = false;
              c.closest('.pick-row').style.background = '';
            });
            pickHint.textContent = `${total} card(s) · 0 selected`;
            notify();
          },
        },
        'Clear',
      ),
    ),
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
        ...rows.map((row) => {
          const key = row.iccid || row.imsi;
          const box = h('input', {
            type: 'checkbox',
            checked: chosen.has(key),
            onclick: (event) => event.stopPropagation(),
            onchange: (event) => {
              if (event.target.checked) chosen.add(key);
              else chosen.delete(key);
              row.style.background = chosen.has(key) ? '#fef2f2' : '';
              pickHint.textContent = `${total} card(s) · ${chosen.size} selected`;
              notify();
            },
          });

          // A div with an explicit grid: a global label rule was collapsing these.
          const line = h(
            'div',
            {
              class: 'pick-row',
              style: {
                display: 'grid',
                gridTemplateColumns: '24px minmax(0, 1fr) minmax(0, 1fr)',
                alignItems: 'center',
                gap: '12px',
                padding: '10px 12px',
                borderBottom: '1px solid #f1f4f7',
                cursor: 'pointer',
                textAlign: 'left',
                background: chosen.has(key) ? '#fef2f2' : '',
              },
              onclick: () => {
                box.checked = !box.checked;
                box.dispatchEvent(new Event('change'));
              },
            },
            box,
            h(
              'span',
              { class: 'mono', style: { fontWeight: '600', fontSize: '13px' } },
              row.iccid ?? '—',
            ),
            h(
              'span',
              { style: { color: 'var(--muted)', fontSize: '12px' } },
              row.imsi ?? '—',
            ),
          );
          return line;
        }),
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
