// Requests tab: counter managers submit, admins approve.
import { banner, h, icon, table, errorText } from '../ui.js';
import {
  fetchStockRequestItems,
  fetchStockRequests,
  reviewStockRequest,
  submitStockRequest,
  fetchUsers,
} from '../data.js';
import { isIccid, isImsi } from '../iccid.js';

/** Minimal dialog: same look as the Users dialogs, but local to this panel. */
function openModal({ title, subtitle, body }) {
  const dialog = h(
    'div',
    { class: 'modal', role: 'dialog', 'aria-modal': 'true' },
    h(
      'div',
      { class: 'modal-head' },
      h(
        'div',
        {},
        h('h2', {}, title),
        subtitle ? h('p', { class: 'cell-sub' }, subtitle) : null,
      ),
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

const day = (iso) => (iso ? new Date(iso).toLocaleString() : '—');

const statusPill = (status) => {
  const tone =
    status === 'approved' ? 'ok' : status === 'pending' ? 'warn' : status === 'partial' ? 'warn' : 'off';
  return h('span', { class: `pill ${tone}` }, status);
};

/** Split text into records: "imsi", "imsi,iccid" or "iccid" per line. */
export function parseRecords(text) {
  const out = [];
  for (const raw of String(text ?? '').split(/\r?\n/)) {
    const line = raw.trim();
    if (!line) continue;
    const parts = line.split(/[,;\t ]+/).filter(Boolean);
    if (!parts.length) continue;
    const digits = parts.map((p) => p.replace(/\D/g, '')).filter(Boolean);
    if (!digits.length) continue;
    // One rule everywhere: 20 digits starting 89 with a valid check digit is an
    // ICCID; 15 digits is an IMSI. A pair keeps both.
    const imsi = digits.find((d) => isImsi(d)) ?? null;
    const iccid = digits.find((d) => isIccid(d)) ?? null;
    if (!imsi && !iccid) continue;
    out.push({ imsi, iccid });
  }
  return out;
}

/** Inclusive numeric series, e.g. 63790001057985..63790001058184. */
export function buildSeries(from, to) {
  const a = String(from ?? '').trim();
  const b = String(to ?? '').trim();
  if (!/^\d+$/.test(a) || !/^\d+$/.test(b) || a.length !== b.length) return [];
  const start = BigInt(a);
  const end = BigInt(b);
  if (end < start) return [];
  const width = a.length;
  const out = [];
  for (let v = start; v <= end && out.length < 5000; v += 1n) {
    const id = v.toString().padStart(width, '0');
    // A numeric series can only include the numbers that pass the ICCID rule;
    // consecutive 20-digit values mostly fail Luhn, so they are dropped here.
    if (isIccid(id)) out.push({ iccid: id });
    else if (isImsi(id)) out.push({ imsi: id });
  }
  return out;
}

export function requestsPanel({ profile, onChanged }) {
  const isAdmin = profile.role === 'admin';
  const canRequest = profile.role === 'team_leader';

  const state = { requests: [], preview: [], busy: false };
  const listSlot = h('div', {});
  const statusSlot = h('div', {});
  const previewSlot = h('div', { style: { marginTop: '10px' } });

  async function load() {
    try {
      state.requests = await fetchStockRequests();
    } catch (error) {
      statusSlot.replaceChildren(banner('error', errorText(error)));
      state.requests = [];
    }
    drawList();
  }

  function openReview(request) {
    const body = h('div', {});
    const modal = openModal({
      title: `Request ${request.ref}`,
      subtitle: `${request.item_count} record(s) · ${request.status}`,
      body,
    });

    // A request can hold thousands of records. Render a page at a time, with a
    // search and an explicit select-all, instead of dumping every row.
    const PAGE = 100;
    const state = { items: [], page: 0, query: '', chosen: new Set() };

    const search = h('input', {
      type: 'search',
      placeholder: 'Filter ICCID or IMSI…',
      oninput: (event) => {
        state.query = event.target.value.trim();
        state.page = 0;
        drawItems();
      },
    });

    const summary = h('p', { class: 'sub', style: { margin: '6px 0 10px' } }, 'Loading records…');
    const itemsSlot = h('div', {});
    const pagerSlot = h('div', { class: 'req-pager' });
    const feedback = h('div', {});
    const reason = h('input', { type: 'text', placeholder: 'Reason (required to reject)' });

    const filtered = () => {
      const q = state.query.toLowerCase();
      return q
        ? state.items.filter(
            (item) =>
              String(item.imsi ?? '').includes(q) || String(item.iccid ?? '').includes(q),
          )
        : state.items;
    };

    const drawItems = () => {
      const rows = filtered();
      const pages = Math.max(1, Math.ceil(rows.length / PAGE));
      state.page = Math.min(state.page, pages - 1);
      const slice = rows.slice(state.page * PAGE, state.page * PAGE + PAGE);

      summary.textContent = `${state.items.length} record(s)${
        state.query ? ` · ${rows.length} match “${state.query}”` : ''
      } · page ${state.page + 1} of ${pages}`;

      itemsSlot.replaceChildren(
        h('div', { class: 'req-head' }, h('span', {}, ''), h('span', {}, 'IMSI'), h('span', {}, 'ICCID'), h('span', {}, 'Status')),
        ...slice.map((item) =>
          h(
            'label',
            { class: 'req-item' },
            h('input', {
              type: 'checkbox',
              disabled: request.status !== 'pending',
              checked: item.status === 'approved' || state.chosen.has(item.id),
              onchange: (event) => {
                if (event.target.checked) state.chosen.add(item.id);
                else state.chosen.delete(item.id);
              },
            }),
            h('span', { class: 'req-id' }, item.imsi ?? '—'),
            h('span', { class: 'req-id' }, item.iccid ?? '—'),
            statusPill(item.status),
          ),
        ),
      );

      pagerSlot.replaceChildren(
        rows.length > PAGE
          ? h(
              'div',
              { style: { display: 'flex', gap: '8px', alignItems: 'center', marginTop: '10px' } },
              h(
                'button',
                {
                  class: 'btn secondary sm',
                  type: 'button',
                  disabled: state.page === 0,
                  onclick: () => {
                    state.page -= 1;
                    drawItems();
                  },
                },
                '‹ Prev',
              ),
              h('span', { class: 'hint' }, `${state.page + 1} / ${pages}`),
              h(
                'button',
                {
                  class: 'btn secondary sm',
                  type: 'button',
                  disabled: state.page >= pages - 1,
                  onclick: () => {
                    state.page += 1;
                    drawItems();
                  },
                },
                'Next ›',
              ),
            )
          : null,
      );
    };

    fetchStockRequestItems(request.id)
      .then((items) => {
        state.items = items;
        const first = items[0];
        const last = items[items.length - 1];
        const idOf = (item) => item.iccid ?? item.imsi ?? '';
        if (items.length > 1) {
          summary.textContent = !request.status || true
            ? `${items.length} record(s) · ${idOf(first)} → ${idOf(last)}`
            : '';
        }
        drawItems();
      })
      .catch((error) => itemsSlot.replaceChildren(banner('error', errorText(error))));

    const all = () => filtered().map((i) => i.id);

    const approve = h(
      'button',
      {
        class: 'btn',
        type: 'button',
        onclick: async () => {
          feedback.replaceChildren();
          const ids = state.chosen.size ? [...state.chosen] : all();
          if (!ids.length) {
            feedback.replaceChildren(banner('error', 'Tick the records to approve.'));
            return;
          }
          approve.disabled = true;
          try {
            const result = await reviewStockRequest(request.id, ids, reason.value.trim() || null);
            feedback.replaceChildren(
              banner('ok', `${result.status}: ${result.approved} approved, ${result.rejected} rejected.`),
            );
            request.status = result.status;
            await load();
            onChanged?.();
          } catch (error) {
            feedback.replaceChildren(banner('error', errorText(error)));
          } finally {
            approve.disabled = false;
          }
        },
      },
      'Approve selected',
    );

    const approveAll = h(
      'button',
      {
        class: 'btn secondary',
        type: 'button',
        onclick: async () => {
          feedback.replaceChildren();
          approveAll.disabled = true;
          try {
            const result = await reviewStockRequest(request.id, all(), null);
            feedback.replaceChildren(
              banner('ok', `${result.status}: ${result.approved} approved.`),
            );
            await load();
            onChanged?.();
          } catch (error) {
            feedback.replaceChildren(banner('error', errorText(error)));
          } finally {
            approveAll.disabled = false;
          }
        },
      },
      'Approve all',
    );

    const reject = h(
      'button',
      {
        class: 'btn secondary',
        type: 'button',
        onclick: async () => {
          feedback.replaceChildren();
          const why = reason.value.trim();
          if (!why) {
            feedback.replaceChildren(banner('error', 'Give a reason for the rejection.'));
            return;
          }
          reject.disabled = true;
          try {
            await reviewStockRequest(request.id, [], why);
            feedback.replaceChildren(banner('ok', 'Request rejected.'));
            await load();
            onChanged?.();
          } catch (error) {
            feedback.replaceChildren(banner('error', errorText(error)));
          } finally {
            reject.disabled = false;
          }
        },
      },
      'Reject all',
    );

    body.append(
      h('div', { class: 'req-tools' }, h('div', { class: 'search' }, search)),
      summary,
      itemsSlot,
      pagerSlot,
      h('div', { style: { marginTop: '14px' } }, reason),
      h(
        'div',
        { style: { marginTop: '12px', display: 'flex', gap: '8px', flexWrap: 'wrap' } },
        request.status === 'pending' ? approveAll : null,
        request.status === 'pending' ? approve : null,
        request.status === 'pending' ? reject : null,
        h('button', { class: 'btn secondary', type: 'button', onclick: () => modal.close() }, 'Close'),
      ),
      feedback,
    );
  }

  function drawList() {
    listSlot.replaceChildren(
      table(
        [
          { label: 'Reference', value: (r) => h('span', { class: 'cell-strong' }, r.ref) },
          {
            label: 'Requested by',
            value: (r) =>
              h(
                'div',
                {},
                h('div', {}, r.requester_name ?? '—'),
                h('div', { class: 'cell-sub' }, [r.outlet_name, r.region_name].filter(Boolean).join(' · ')),
              ),
          },
          { label: 'Records', value: (r) => String(r.item_count) },
          { label: 'Status', value: (r) => statusPill(r.status) },
          { label: 'Submitted', value: (r) => day(r.created_at) },
          { label: 'Reviewed', value: (r) => day(r.reviewed_at) },
          {
            label: '',
            value: (r) =>
              h(
                'button',
                { class: 'btn secondary sm', type: 'button', onclick: () => openReview(r) },
                isAdmin ? 'Review' : 'View',
              ),
          },
        ],
        state.requests,
        'No requests yet.',
      ),
    );
  }

  // ---- submit form (counter managers only) -------------------------------------
  let form = null;
  if (canRequest) {
    const mode = h(
      'select',
      {},
      h('option', { value: 'auto' }, 'Auto series (from → to)'),
      h('option', { value: 'manual' }, 'Manual list'),
      h('option', { value: 'csv' }, 'CSV / Excel paste'),
    );
    const from = h('input', { type: 'text', placeholder: '63790001057985' });
    const to = h('input', { type: 'text', placeholder: '63790001058184' });
    const text = h('textarea', { rows: '6', placeholder: 'one record per line, e.g. 63790001057985 or 63790001057985,89252637990000001234' });
    const note = h('input', { type: 'text', placeholder: 'optional note' });
    const auto = h('div', {}, from, ' ', to);
    const manual = h('div', { style: { display: 'none' } }, text);

    const syncMode = () => {
      auto.style.display = mode.value === 'auto' ? '' : 'none';
      manual.style.display = mode.value === 'auto' ? 'none' : '';
    };
    mode.addEventListener('change', syncMode);

    const compute = () => {
      const records =
        mode.value === 'auto' ? buildSeries(from.value, to.value) : parseRecords(text.value);
      state.preview = records;
      previewSlot.replaceChildren(
        records.length
          ? h(
              'div',
              { class: 'hint' },
              `${records.length} record(s) ready · first: ${records[0].imsi ?? records[0].iccid} · last: ${
                records[records.length - 1].imsi ?? records[records.length - 1].iccid
              }`,
            )
          : h('div', { class: 'hint' }, 'Nothing to submit yet.'),
      );
      return records;
    };

    [from, to, text].forEach((el) => el.addEventListener('input', compute));

    // Reading a .csv/.txt client-side avoids needing storage uploads.
    const file = h('input', { type: 'file', accept: '.csv,.txt,.xlsx,.xls' });
    file.addEventListener('change', async () => {
      const picked = file.files?.[0];
      if (!picked) return;

      try {
        if (/\.xlsx$/i.test(picked.name)) {
          // Read the first sheet and keep the numeric cells: a header row simply
          // produces no digits and is skipped.
          const ExcelJS = (await import('exceljs')).default;
          const wb = new ExcelJS.Workbook();
          await wb.xlsx.load(await picked.arrayBuffer());
          const sheet = wb.worksheets[0];
          const lines = [];
          sheet.eachRow((row) => {
            const cells = row.values
              .slice(1)
              .map((v) => String(v ?? '').replace(/\D/g, ''))
              .filter(Boolean);
            if (cells.length) lines.push(cells.join(','));
          });
          text.value = lines.join('\n');
        } else {
          text.value = await picked.text();
        }
        mode.value = 'csv';
        syncMode();
        compute();
      } catch (error) {
        statusSlot.replaceChildren(banner('error', 'Could not read that file: ' + error.message));
      }
    });

    const submit = h(
      'button',
      { class: 'btn', type: 'submit' },
      'Submit request',
    );

    form = h(
      'form',
      {
        class: 'panel',
        style: { maxWidth: '620px', marginBottom: '18px' },
        onsubmit: async (event) => {
          event.preventDefault();
          const records = compute();
          if (!records.length) return;
          submit.disabled = true;
          try {
            const ref = await submitStockRequest(note.value.trim() || null, records);
            statusSlot.replaceChildren(
              banner('ok', `Request ${ref} submitted — an administrator will review it.`),
            );
            text.value = '';
            from.value = to.value = '';
            compute();
            await load();
          } catch (error) {
            statusSlot.replaceChildren(banner('error', errorText(error)));
          } finally {
            submit.disabled = false;
          }
        },
      },
      h('h2', { style: { margin: '0 0 4px', fontSize: '16px' } }, 'New inventory request'),
      h(
        'p',
        { class: 'sub', style: { margin: '0 0 14px' } },
        'Approved records are added to your inventory automatically. Pending or rejected records never enter stock.',
      ),
      h('label', { class: 'field' }, h('span', {}, 'How to enter'), mode),
      h('div', { style: { marginTop: '12px' } }, auto, manual),
      h('div', { style: { marginTop: '12px' } }, file),
      h('label', { class: 'field', style: { marginTop: '12px' } }, h('span', {}, 'Note (optional)'), note),
      previewSlot,
      h('div', { style: { marginTop: '14px' } }, submit),
    );
    compute();
  }

  const wrap = h(
    'div',
    {},
    statusSlot,
    form,
    h('h2', { style: { margin: '6px 0 10px', fontSize: '16px' } }, isAdmin ? 'All requests' : 'My requests'),
    listSlot,
  );

  load();
  return wrap;
}
