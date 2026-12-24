// Picker: From/To range, a searchable stock list, and the batch file.
import { h, icon } from '../ui.js';
import { readBatchFile } from './batch-file.js';
import { isIccid, isImsi } from '../iccid.js';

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
  // Assigning wants a card you already hold, so the stock search leads there;
  // without a search provider (Load) the batch file leads.
  const modes = search
    ? [
        ['pick', 'Search stock'],
        ['file', 'Batch file'],
        ['range', 'From / To'],
      ]
    : [
        ['file', 'Batch file'],
        ['list', 'Paste list'],
        ['range', 'From / To'],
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
    placeholder: 'Search ICCID or IMSI…',
    class: 'mono-input',
    style: { borderRadius: '10px 0 0 10px' },
  });
  query.addEventListener('keydown', (event) => {
    if (event.key === 'Enter') {
      event.preventDefault();
      runSearch();
    }
  });

  const searchButton = h(
    'button',
    {
      class: 'pick-search-btn',
      type: 'button',
      'aria-label': 'Search',
      onclick: () => runSearch(),
    },
    icon('search', 18, 'ico', true),
  );

  const results = h('div', { class: 'pick-table' });
  const pager = h('div', { class: 'pick-pager' });
  const pickHint = h('div', { class: 'hint' }, 'Showing the cards you hold.');
  const chosen = new Set();

  const pickBox = h(
    'div',
    {},
    h('div', { class: 'pick-searchbar' }, query, searchButton),
    h(
      'div',
      {
        style: {
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          gap: '12px',
          margin: '10px 0',
        },
      },
      pickHint,
      h(
        'button',
        {
          class: 'btn ghost sm',
          type: 'button',
          onclick: () => {
            chosen.clear();
            runSearch();
            pickHint.textContent = `${total} card(s) · 0 selected`;
            notify();
          },
        },
        'Clear selection',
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

  // ----------------------------------------------------------------- list --
  const paste = h('textarea', {
    class: 'mono-input paste-list',
    rows: 6,
    placeholder: 'One per line, or separated by commas:\n637900001058158\n637900001057866\n89252637900010581588',
    oninput: () => notify(),
  });
  const pasteNote = h('div', { class: 'hint', style: { marginTop: '8px' } }, '');
  const listBox = h(
    'div',
    {},
    paste,
    pasteNote,
    h(
      'p',
      { class: 'hint', style: { marginTop: '6px' } },
      'ICCIDs (20 digits, start with 89, valid check digit) or IMSIs (15 digits). Anything else is counted and shown, never loaded.',
    ),
  );

  /** The pasted values, split on anything that is not a digit run. */
  const pastedIds = () => {
    const text = paste.value ?? '';
    const tokens = text
      .split(/[^0-9]+/)
      .map((v) => v.trim())
      .filter(Boolean);
    const ids = [];
    const seen = new Set();
    let duplicates = 0;
    let bad = 0;
    for (const value of tokens) {
      if (!isIccid(value) && !isImsi(value)) {
        bad += 1;
        continue;
      }
      if (seen.has(value)) {
        duplicates += 1;
        continue;
      }
      seen.add(value);
      ids.push(value);
    }
    return { ids: ids.slice(0, MAX_RANGE), total: ids.length, duplicates, bad };
  };

  // --------------------------------------------------------------- state ---
  let mode = 'range';

  const boxes = { range: rangeBox, pick: pickBox, file: fileBox, list: listBox };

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

  const MAX_RANGE = 200;

  const rangeIds = () => {
    const a = digits(from.value);
    const b = digits(to.value);
    if (!a) return [];

    // Typing only From is a single card; typing To makes a range.
    const end = b || a;
    if (BigInt(end) < BigInt(a)) return [];

    const width = a.length;
    const span = Number(BigInt(end) - BigInt(a)) + 1;
    if (span > MAX_RANGE) return []; // the limit is 200 cards per load

    const out = [];
    for (let v = BigInt(a); v <= BigInt(end) && out.length < MAX_RANGE; v += 1n) {
      out.push(v.toString().padStart(width, '0'));
    }
    return out;
  };

  /** A guard against a mistyped digit: the ends must look like the same card type. */
  const rangeProblem = () => {
    const a = digits(from.value);
    const b = digits(to.value);
    if (!a) return '';
    const looksIccid = a.length === 20;
    const expected = looksIccid ? '892526379' : '63790';
    if (!a.startsWith(expected)) {
      return `From should start with ${expected} for an ${looksIccid ? 'ICCID' : 'IMSI'}.`;
    }
    if (b && b.length !== a.length) return 'From and To have different lengths.';
    if (b && BigInt(b) < BigInt(a)) return 'To is before From.';
    const span = b ? Number(BigInt(b) - BigInt(a)) + 1 : 1;
    if (span > MAX_RANGE) return `That is ${span} cards; the limit is ${MAX_RANGE} per load.`;
    return '';
  };

  const collect = () => {
    if (mode === 'file') return fileIds;
    if (mode === 'list') return pastedIds().ids;
    if (mode === 'pick') return [...chosen];
    return rangeIds();
  };

  const collectPairs = () => (mode === 'file' ? filePairs : []);

  function notify() {
    if (mode === 'list') {
      const pasted = pastedIds();
      const parts = [];
      if (pasted.ids.length) parts.push(`${pasted.ids.length} card(s) read`);
      if (pasted.duplicates) parts.push(`${pasted.duplicates} duplicate(s) ignored`);
      if (pasted.bad) parts.push(`${pasted.bad} value(s) skipped — wrong digits`);
      if (pasted.total > pasted.ids.length) parts.push(`only the first ${MAX_RANGE} load`);
      pasteNote.textContent = parts.length ? parts.join(' · ') : 'Paste the numbers above.';
      onChange?.(pasted.ids);
      return;
    }
    if (mode === 'range') {
      const problem = rangeProblem();
      const ids = rangeIds();
      rangeHint.textContent = problem
        ? problem
        : ids.length
          ? `${ids.length} card(s) · ${ids[0]}${ids.length > 1 ? ' → ' + ids[ids.length - 1] : ''}`
          : 'Enter the first and last card.';
      rangeHint.style.color = problem ? 'var(--red)' : '';
    }
    onChange?.(collect());
  }

  from.addEventListener('input', notify);
  to.addEventListener('input', notify);

  // The list opens with the first page, so nothing has to be typed to start.
  let timer = 0;
  let page = 0;
  let total = 0;
  let pageSize = 10;
  let lastTerm = '';
  let lastRows = [];

  const drawPager = () => {
    const pages = Math.max(1, Math.ceil(total / pageSize));

    // A small window of page numbers around the current one.
    const numbers = [];
    const from = Math.max(0, Math.min(page - 2, pages - 5));
    for (let i = from; i < Math.min(pages, from + 5); i += 1) numbers.push(i);

    const go = (target) => {
      if (target < 0 || target >= pages || target === page) return;
      page = target;
      runSearch();
    };

    pager.replaceChildren(
      h(
        'div',
        { class: 'pager-pages' },
        h('button', { class: 'page-btn', type: 'button', disabled: page === 0, onclick: () => go(0) }, '«'),
        h('button', { class: 'page-btn', type: 'button', disabled: page === 0, onclick: () => go(page - 1) }, '‹'),
        ...numbers.map((n) =>
          h(
            'button',
            {
              class: 'page-btn' + (n === page ? ' active' : ''),
              type: 'button',
              onclick: () => go(n),
            },
            String(n + 1),
          ),
        ),
        h('button', { class: 'page-btn', type: 'button', disabled: page >= pages - 1, onclick: () => go(page + 1) }, '›'),
        h('button', { class: 'page-btn', type: 'button', disabled: page >= pages - 1, onclick: () => go(pages - 1) }, '»'),
      ),
      h(
        'label',
        { class: 'page-size' },
        h(
          'select',
          {
            onchange: (event) => {
              pageSize = Number(event.target.value) || 10;
              page = 0;
              runSearch();
            },
          },
          ...[10, 25, 50].map((n) =>
            h('option', { value: String(n), selected: n === pageSize }, `${n} items per page`),
          ),
        ),
      ),
    );
    pager.style.display = pages > 1 ? '' : 'none';
  };

  const drawResults = (rows) => {
    lastRows = rows;
    results.replaceChildren(
      h(
        'div',
        { class: 'pick-head' },
        h('span', {}, 'ICCID'),
        h('span', {}, 'IMSI'),
        h('span', {}, 'Outlet'),
        h('span', {}, 'Action'),
      ),
      ...(rows.length
        ? rows.map((row) => {
            const key = row.iccid || row.imsi;
            // A value that is neither a real ICCID nor an IMSI came from a broken
            // file; it must not be handed to anyone.
            const broken = row.iccid ? !isIccid(row.iccid) : false;
            const box = h('input', {
              type: 'checkbox',
              checked: chosen.has(key),
              disabled: broken,
              onchange: (event) => {
                if (event.target.checked) chosen.add(key);
                else chosen.delete(key);
                line.classList.toggle('selected', chosen.has(key));
                pickHint.textContent = `${total} card(s) · ${chosen.size} selected`;
                notify();
              },
            });

            const line = h(
              'div',
              {
                class: 'pick-row' + (broken ? ' pick-row-bad' : ''),
                title: broken ? 'This is not a valid 20-digit ICCID starting 89 — do not assign it' : null,
                onclick: (event) => {
                  if (broken || event.target === box) return;
                  box.checked = !box.checked;
                  box.dispatchEvent(new Event('change'));
                },

              },
              h('span', { class: 'mono' }, row.iccid ?? row.imsi ?? '—'),
              h(
                'span',
                { class: 'pick-imsi mono' },
                broken
                  ? `${row.imsi ?? '—'} · ${row.iccid.length} digits, not a valid ICCID`
                  : (row.imsi ?? '—'),
              ),
              h('span', { class: 'pick-outlet' }, row.outlet_name ?? '—'),
              h('span', { class: 'pick-action' }, box),
            );
            return line;
          })
        : [h('div', { class: 'pick-empty' }, 'No card matches that search.')]),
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
      const result = await search.fetch(term, page, pageSize);
      const rows = result.rows ?? [];
      total = Number(result.total ?? rows.length);

      pickHint.textContent = total
        ? `${total} card(s) you may hand out${term ? ' matching ' + term : ''} · ${chosen.size} selected`
        : term
          ? 'No card you may hand out matches that.'
          : 'No cards available to you — load a batch or ask a colleague in your outlet.';

      drawResults(rows);
      drawPager();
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
      // One load is 200 cards at most; take the first 200 and say so.
      const LIMIT = 200;
      const over = parsed.ids.length > LIMIT;
      fileIds = parsed.ids.slice(0, LIMIT);
      filePairs = parsed.pairs.slice(0, LIMIT);
      const dupNote = parsed.duplicates
        ? ` · ${parsed.duplicates} duplicate row(s) ignored`
        : '';
      const cutNote = over ? ` · only the first ${LIMIT} will load` : '';
      // A wrong digit count is the most common bad file: name it instead of
      // silently dropping the row.
      const badList = parsed.bad ?? [];
      const badNote = badList.length
        ? ` · ${badList.length} row(s) skipped, not a valid ICCID or IMSI (${badList
            .slice(0, 3)
            .map((v) => v + ' = ' + v.length)
            .join(', ')}${badList.length > 3 ? '…' : ''})`
        : '';
      fileNote.textContent =
        (parsed.pairs.length
          ? `${parsed.ids.length} card(s) · ${parsed.pairs.length} with IMSI and ICCID`
          : `${parsed.ids.length} card(s) read`) +
        dupNote +
        cutNote +
        badNote;
      notify();
    } catch (error) {
      fileNote.textContent = 'Could not read that file: ' + error.message;
    }
  });

  select(search ? 'pick' : 'file');

  return {
    el: h('div', {}, chips, h('div', { style: { marginTop: '14px' } }, rangeBox, pickBox, fileBox, listBox)),
    collect,
    collectPairs,
    reset: () => {
      chosen.clear();
      query.value = '';
      results.replaceChildren();
    },
  };
}
