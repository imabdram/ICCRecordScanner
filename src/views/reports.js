import { banner, errorText, h, table } from '../ui.js';
import {
  fetchOutletOverview,
  fetchRepStockStats,
  fetchStockAssignments,
  fetchWrittenOff,
} from '../data.js';

const monthKey = (value) => (value ? String(value).slice(0, 7) : '');
const inMonth = (value, month) => !month || monthKey(value) === month;

const money = (n) => new Intl.NumberFormat().format(Number(n ?? 0));

/**
 * Reports: a month of stock by rep, by outlet, the damaged list and the movements,
 * each downloadable.
 */
export async function renderReports(root, { profile }) {
  const status = h('div', { style: { marginBottom: '12px' } });
  const body = h('div', { class: 'stack' }, h('p', { class: 'sub' }, 'Loading the month…'));

  const monthInput = h('input', {
    type: 'month',
    class: 'mono-input',
    style: { maxWidth: '180px' },
    value: new Date().toISOString().slice(0, 7),
    onchange: () => load(monthInput.value),
  });

  const download = (name, headers, rows) => {
    const csv = [headers.join(','), ...rows.map((r) => r.join(','))].join('\n');
    const url = URL.createObjectURL(new Blob([csv], { type: 'text/csv' }));
    const link = h('a', { href: url, download: name });
    document.body.append(link);
    link.click();
    link.remove();
    URL.revokeObjectURL(url);
  };

  const section = (title, columns, rows, empty, csvName, csvHeaders, csvRows) =>
    h(
      'section',
      { class: 'panel' },
      h(
        'div',
        { class: 'panel-head' },
        h('h2', { style: { margin: '0' } }, title),
        csvRows?.length
          ? h(
              'button',
              {
                class: 'btn ghost sm',
                type: 'button',
                onclick: () => download(csvName, csvHeaders, csvRows),
              },
              'CSV',
            )
          : null,
      ),
      table(columns, rows, empty),
    );

  const load = async (month) => {
    try {
      const [reps, outlets, damaged, movements] = await Promise.all([
        fetchRepStockStats(),
        fetchOutletOverview(),
        fetchWrittenOff(500),
        fetchStockAssignments(500),
      ]);

      const monthDamaged = damaged.filter((r) => inMonth(r.written_at ?? r.updated_at, month));
      const monthMoves = movements.filter((r) => inMonth(r.created_at ?? r.createdAt, month));

      body.replaceChildren(
        section(
          'Cards by rep',
          [
            { label: 'Rep', value: (r) => h('span', { class: 'cell-strong' }, r.full_name || r.username) },
            { label: 'Outlet', value: (r) => r.outlet_name ?? '—' },
            { label: 'Total Given', value: (r) => money(r.given) },
            { label: 'Available', value: (r) => money(r.remaining) },
            { label: 'Scanned', value: (r) => money(r.registered) },
            { label: 'Returned', value: (r) => money(r.returned) },
            { label: 'Damaged', value: (r) => money(r.damaged) },
          ],
          reps,
          'No reps in scope.',
          'cards-by-rep.csv',
          ['Rep', 'Outlet', 'Total Given', 'Available', 'Scanned', 'Returned', 'Damaged'],
          reps.map((r) => [
            JSON.stringify(r.full_name || r.username),
            JSON.stringify(r.outlet_name ?? ''),
            r.given ?? 0,
            r.remaining ?? 0,
            r.registered ?? 0,
            r.returned ?? 0,
            r.damaged ?? 0,
          ]),
        ),
        section(
          'Cards by outlet',
          [
            { label: 'Outlet', value: (r) => h('span', { class: 'cell-strong' }, r.outlet_name ?? r.name ?? '—') },
            { label: 'Region', value: (r) => r.region_name ?? '—' },
            { label: 'Reps', value: (r) => money(r.reps) },
            { label: 'Scans', value: (r) => money(r.scans) },
            { label: 'In stock', value: (r) => money(r.remaining) },
          ],
          outlets,
          'No outlets in scope.',
          'cards-by-outlet.csv',
          ['Outlet', 'Region', 'Reps', 'Scans', 'In stock'],
          outlets.map((r) => [
            JSON.stringify(r.outlet_name ?? r.name ?? ''),
            JSON.stringify(r.region_name ?? ''),
            r.reps ?? 0,
            r.scans ?? 0,
            r.remaining ?? 0,
          ]),
        ),
        section(
          'Damaged and returned · ' + month,
          [
            { label: 'ICCID', value: (r) => h('span', { class: 'mono' }, r.iccid ?? '—') },
            { label: 'Rep', value: (r) => r.rep_name ?? '—' },
            { label: 'Status', value: (r) => r.to_status ?? r.status ?? '—' },
            { label: 'When', value: (r) => (r.written_at ? new Date(r.written_at).toLocaleDateString() : '—') },
            { label: 'Reason', value: (r) => r.reason ?? '—' },
          ],
          monthDamaged,
          'Nothing damaged or returned this month.',
          'damaged-' + month + '.csv',
          ['ICCID', 'Rep', 'Status', 'When', 'Reason'],
          monthDamaged.map((r) => [
            r.iccid ?? '',
            JSON.stringify(r.rep_name ?? ''),
            r.to_status ?? r.status ?? '',
            r.written_at ?? '',
            JSON.stringify(r.reason ?? ''),
          ]),
        ),
        section(
          'Movements · ' + month,
          [
            { label: 'When', value: (r) => (r.created_at ? new Date(r.created_at).toLocaleString() : '—') },
            { label: 'ICCID', value: (r) => h('span', { class: 'mono' }, r.iccid ?? '—') },
            { label: 'From', value: (r) => r.from_name ?? '—' },
            { label: 'To', value: (r) => r.to_name ?? r.to_status ?? '—' },
            { label: 'Status', value: (r) => r.to_status ?? '—' },
          ],
          monthMoves,
          'No movements this month.',
          'movements-' + month + '.csv',
          ['When', 'ICCID', 'From', 'To', 'Status'],
          monthMoves.map((r) => [
            r.created_at ?? '',
            r.iccid ?? '',
            JSON.stringify(r.from_name ?? ''),
            JSON.stringify(r.to_name ?? r.to_status ?? ''),
            r.to_status ?? '',
          ]),
        ),
      );
    } catch (error) {
      status.replaceChildren(banner('error', errorText(error)));
    }
  };

  await load(monthInput.value);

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
          h('h1', {}, 'Reports'),
          h('p', { class: 'sub' }, 'A month of stock, damaged cards and movements.'),
        ),
        h('div', { class: 'row-actions' }, monthInput),
      ),
      status,
      body,
    ),
  );
}
