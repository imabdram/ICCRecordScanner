/**
 * Read a batch file the way the operator actually sends one.
 *
 * The sample files are header-driven:
 *
 *   IMSI              MSISDN
 *   637900001057585   717983373
 *
 * A nine-digit phone number is not a card, so columns are chosen by header first
 * and by length only when there is no header. A file with both IMSI and ICCID
 * yields ready-made pairs, which is better than deriving them.
 */

import { ICCID_RE, IMSI_RE, isIccid, isImsi } from '../iccid.js';

export { ICCID_RE, IMSI_RE };

const clean = (value) => String(value ?? '').replace(/[^\d]/g, '');

function headerIndexes(row) {
  const names = row.map((cell) => String(cell ?? '').trim().toLowerCase());
  const find = (needles) => names.findIndex((n) => needles.some((needle) => n.includes(needle)));
  return {
    imsi: find(['imsi']),
    iccid: find(['iccid', 'sim serial', 'serial']),
  };
}

/**
 * @param {string[][]} rows raw cell values, header row included
 * @returns {{ ids: string[], pairs: {imsi: string, iccid: string}[], source: string }}
 */
export function parseBatchRows(rows) {
  const table = (rows ?? []).filter((row) => row && row.some((cell) => String(cell ?? '').trim()));
  if (!table.length) return { ids: [], pairs: [], bad: [], source: 'empty' };

  const first = table[0];
  const looksLikeHeader = first.some((cell) => /[a-z]/i.test(String(cell ?? '')));
  const cols = looksLikeHeader ? headerIndexes(first) : { imsi: -1, iccid: -1 };
  const body = looksLikeHeader ? table.slice(1) : table;

  const hasHeaders = cols.imsi >= 0 || cols.iccid >= 0;
  const ids = [];
  const seen = new Set();
  const pairs = [];
  const bad = [];
  let duplicates = 0;

  for (const row of body) {
    const cells = row.map(clean);

    let imsi = '';
    let iccid = '';

    if (hasHeaders) {
      if (cols.imsi >= 0) imsi = cells[cols.imsi] ?? '';
      if (cols.iccid >= 0) iccid = cells[cols.iccid] ?? '';
      // A header can be present but wrong for this row; fall back to length.
      if (!imsi && !iccid) {
        imsi = cells.find((c) => isImsi(c)) ?? '';
        iccid = cells.find((c) => isIccid(c)) ?? '';
      }
    } else {
      // No header: choose by shape, which also skips MSISDN numbers.
      imsi = cells.find((c) => isImsi(c)) ?? '';
      iccid = cells.find((c) => isIccid(c)) ?? '';
    }

    // A labelled ICCID column that holds a bad value is a bad row, not an IMSI
    // row: name it so the operator can fix the file.
    if (hasHeaders && cols.iccid >= 0 && iccid && !isIccid(iccid)) {
      bad.push(iccid);
      continue;
    }

    // A pair is only useful when each side is the right shape: a 15-digit value in
    // the ICCID column is an IMSI, not a pairing.
    if (isImsi(imsi) && isIccid(iccid)) pairs.push({ imsi, iccid });
    // Never promote an invalid ICCID from a labelled column into the id list;
    // it would be loaded and then rejected (or stored) further down the line.
    const preferred = isIccid(iccid) ? iccid : isImsi(imsi) ? imsi : '';
    if (!preferred) {
      // Nothing looked like a card. Report it rather than dropping it silently: a
      // 13-digit value is a truncated number, not a card.
      // Name the rejected ICCID itself when the file had one in that column.
      const candidate = iccid || cells.find((c) => /^\d{8,}$/.test(c)) || cells.find(Boolean) || '';
      if (candidate) bad.push(candidate);
      continue;
    }
    if (seen.has(preferred)) {
      duplicates += 1;
      continue;
    }
    seen.add(preferred);
    ids.push(preferred);
  }

  return {
    ids,
    pairs,
    duplicates,
    bad,
    rows: body.length,
    source: hasHeaders ? 'header' : 'shape',
  };
}

/** Read a File (xlsx or text) into rows, then parse it. */
export async function readBatchFile(file) {
  if (/\.xlsx$/i.test(file.name)) {
    const ExcelJS = (await import('exceljs')).default;
    const workbook = new ExcelJS.Workbook();
    await workbook.xlsx.load(await file.arrayBuffer());
    const sheet = workbook.worksheets[0];
    const rows = [];
    sheet.eachRow((row) => rows.push(row.values.slice(1)));
    return parseBatchRows(rows);
  }

  const text = await file.text();
  const rows = text.split(/\r?\n/).map((line) => line.split(/[,;\t]+/));
  return parseBatchRows(rows);
}
