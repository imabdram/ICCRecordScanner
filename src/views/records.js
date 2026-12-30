import { banner, card, fmtDate, fmtTime, h, icon, mount, noRegionNotice, roleName, skeletonPanel, table, errorText } from '../ui.js';
import { fetchRepSimReport } from '../data.js';
import { deleteScan, fetchScanAssignments, fetchScanMismatches, fetchScans, fetchUsers } from '../data.js';
import { filterScans } from '../filters.js';
import { isIccid } from '../iccid.js';
import { supabase, unwrap } from '../supabase.js';
import { openIccidScanner } from '../scan-camera.js';

function isoToday() {
  const d = new Date();
  const pad = (n) => String(n).padStart(2, '0');
  return d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate());
}

/** Recent scans, newest first, filtered by RLS for this user's role. */
export async function renderRecords(root, { profile, go }) {
  // The database policy decides who may delete; this only hides a control that
  // would fail anyway. Sales reps cannot delete, not even their own scans.
  const canDelete = ['admin', 'supervisor', 'team_leader'].includes(profile.role);
  const reload = () => renderRecords(root, { profile, go });
  mount(root, h('div', {}, skeletonPanel(6)));

  try {
    const [scans, mismatchRows, assignmentRows, simsRows] = await Promise.all([
    fetchScans(1000),
    fetchScanMismatches().catch(() => []),
    fetchScanAssignments().catch(() => []),
    fetchRepSimReport().catch(() => []),
  ]);
  const mismatches = new Map(mismatchRows.map((m) => [m.scan_id, m]));
  const assignments = new Map(assignmentRows.map((a) => [a.scan_id, a]));

    const month = (value) => {
      const d = new Date(value);
      return Number.isNaN(d.getTime()) ? '' : d.toLocaleDateString(undefined, { month: 'long', year: 'numeric' });
    };
    const months = [...new Set(scans.map((s) => month(s.created_at)))];
    const todayCount = scans.filter((s) => {
      const d = new Date(s.created_at);
      const n = new Date();
      return d.toDateString() === n.toDateString();
    }).length;

    const term = h('input', { type: 'search', placeholder: 'Search customer, ICCID or number…' });
    const tableSlot = h('div', {});
    const countSlot = h('span', { class: 'hint' }, '');

    // ---- filters ------------------------------------------------------------
    // Filtering happens in the browser over the rows RLS already allowed. The
    // rep and outlet lists are derived from those rows, so the pickers can never
    // offer something the user is not allowed to see.
    // The page opens on all records: an empty 'today' at 6 PM looks like a broken page.
    // Reset clears the range; the quick chips give one-tap day / range views.
    const today = isoToday();
    const state = { from: today, to: today, rep: '', outlet: '' };

    const reps = [...new Map(scans.map((s) => [s.sales_rep_id, s.sales_rep_name])).entries()]
      .filter(([id, name]) => id && name)
      .sort((a, b) => String(a[1]).localeCompare(String(b[1])));
    const outlets = [...new Set(scans.map((s) => s.outlet_name).filter(Boolean))].sort();

    const fromInput = h('input', { type: 'date', 'aria-label': 'From date', value: today });
    const toInput = h('input', { type: 'date', 'aria-label': 'To date', value: today });

    // Day stepper: one date that sets From and To together, so stepping through
    // days answers "what came in that day". From/To stay for real ranges.
    const dayInput = h('input', { type: 'date', 'aria-label': 'Day', value: today });

    const shiftDay = (delta) => {
      const base = dayInput.value || today;
      const next = new Date(base + 'T00:00:00');
      next.setDate(next.getDate() + delta);
      const iso =
        next.getFullYear() + '-' +
        String(next.getMonth() + 1).padStart(2, '0') + '-' +
        String(next.getDate()).padStart(2, '0');
      dayInput.value = iso;
      fromInput.value = iso;
      toInput.value = iso;
      onFilter();
    };

    const dayStepper = h(
      'div',
      { class: 'day-step' },
      h(
        'button',
        { class: 'btn secondary sm', type: 'button', 'aria-label': 'Previous day', onclick: () => shiftDay(-1) },
        '‹',
      ),
      dayInput,
      h(
        'button',
        { class: 'btn secondary sm', type: 'button', 'aria-label': 'Next day', onclick: () => shiftDay(1) },
        '›',
      ),
    );

    dayInput.addEventListener('change', () => {
      if (!dayInput.value) return;
      fromInput.value = dayInput.value;
      toInput.value = dayInput.value;
      onFilter();
    });

    const repSelect = h(
      'select',
      { 'aria-label': 'Sales rep' },
      h('option', { value: '' }, 'All reps'),
      ...reps.map(([id, name]) => h('option', { value: id }, name)),
    );
    const outletSelect = h(
      'select',
      { 'aria-label': 'Outlet' },
      h('option', { value: '' }, 'All outlets'),
      ...outlets.map((name) => h('option', { value: name }, name)),
    );

    const applyFilters = (rows) =>
      filterScans(rows, { ...state, query: term.value });

    const resetFilters = () => {
      state.from = state.to = state.rep = state.outlet = '';
      fromInput.value = toInput.value = repSelect.value = outletSelect.value = '';
      dayInput.value = today;
      term.value = '';
      draw();
    };

    const onFilter = () => {
      state.from = fromInput.value;
      state.to = toInput.value;
      state.rep = repSelect.value;
      state.outlet = outletSelect.value;
      draw();
    };

    // Quick date presets: one tap instead of typing the same date in three boxes.
    const isoAdd = (delta) => {
      const d = new Date();
      d.setDate(d.getDate() + delta);
      return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
    };
    const monthStart = () => {
      const d = new Date();
      return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-01';
    };
    const presetDefs = [
      ['Today', () => [today, today]],
      ['Yesterday', () => [isoAdd(-1), isoAdd(-1)]],
      ['Last 7 days', () => [isoAdd(-6), today]],
      ['This month', () => [monthStart(), today]],
      ['All time', () => ['', '']],
    ];
    const presetButtons = new Map();
    const setRange = (from, to) => {
      fromInput.value = from;
      toInput.value = to;
      dayInput.value = from && from === to ? from : today;
      onFilter();
    };
    const syncPresetChips = () => {
      for (const [label, button] of presetButtons) {
        const [from, to] = presetDefs.find(([l]) => l === label)[1]();
        const on = (state.from || '') === from && (state.to || '') === to;
        button.classList.toggle('active', on);
        button.setAttribute('aria-pressed', on ? 'true' : 'false');
      }
    };

    const draw = () => {
      const filtered = applyFilters(scans);
      const todayOnly =
        state.from === isoToday() && state.to === state.from && !state.rep && !state.outlet;

      if (todayOnly) {
        countSlot.textContent = `${filtered.length} today · ${scans.length} in scope`;
      } else if (filtered.length === scans.length) {
        countSlot.textContent = `${scans.length} scan${scans.length === 1 ? '' : 's'}`;
      } else {
        countSlot.textContent = `${filtered.length} of ${scans.length} scans`;
      }
      syncPresetChips();

      mount(
        tableSlot,
        table(
          [
            {
              label: 'Customer',
              value: (s) =>
                h(
                  'div',
                  {},
                  h('div', { class: 'cell-strong' }, s.customer_name),
                  h(
                    'div',
                    { class: 'cell-sub mono' },
                    s.iccid,
                    mismatches.has(s.id) && mismatches.get(s.id).assigned_to_name !== s.sales_rep_name
                      ? h(
                          'span',
                          {
                            class: 'flag',
                            title: `Assigned to ${mismatches.get(s.id).assigned_to_name ?? 'another rep'}`,
                          },
                          ` ≠ ${mismatches.get(s.id).assigned_to_name ?? 'another rep'}`,
                        )
                      : null,
                    s.card_damaged
                      ? h('span', { class: 'flag', title: 'Card reported damaged — kept out of exports' }, ' damaged')
                      : null,
                  ),
                ),
            },
            { label: 'Primary', value: (s) => h('span', { class: 'mono' }, s.primary_number) },
            { label: 'Backup', value: (s) => h('span', { class: 'mono' }, s.secondary_number) },
            {
              // One column for the people: the recorder, plus who the card is
              // assigned to only when that differs (or when nobody got it).
              label: 'Sales rep',
              value: (s) => {
                const assigned = assignments.get(s.id)?.assigned_to_name;
                const differs = assigned && assigned !== s.sales_rep_name;
                return h(
                  'div',
                  {},
                  h('div', { class: differs ? 'flag' : '' }, s.sales_rep_name ?? '—'),
                  differs
                    ? h('div', { class: 'cell-sub' }, `card assigned to ${assigned}`)
                    : !assigned
                      ? h('div', { class: 'cell-sub' }, 'card never assigned')
                      : null,
                );
              },
            },
            {
              label: 'Outlet',
              value: (s) => h('div', {}, h('div', {}, s.outlet_name), h('div', { class: 'cell-sub' }, s.region_name ?? '—')),
            },
            {
              label: 'When',
              value: (s) =>
                h('div', {}, h('div', { class: 'num cell-strong' }, fmtTime(s.created_at)), h('div', { class: 'cell-sub' }, fmtDate(s.created_at))),
            },
            {
              label: '',
              value: (s) =>
                h(
                  'div',
                  { class: 'row-actions' },
                  h(
                    'button',
                    {
                      class: 'icon-btn',
                      type: 'button',
                      title: `Edit ${s.iccid}`,
                      'aria-label': `Edit ${s.iccid}`,
                      onclick: () => openEditScan(s, { onSaved: reload }),
                    },
                    icon('edit', 16, 'ico', true),
                  ),
                  canDelete
                    ? h(
                        'button',
                        {
                          class: 'icon-btn danger',
                          type: 'button',
                          title: `Delete ${s.iccid}`,
                          'aria-label': `Delete ${s.iccid}`,
                          onclick: () => confirmDeleteScan(s, { onDeleted: reload }),
                        },
                        icon('trash', 16, 'ico', true),
                      )
                    : null,
                ),
            },
          ],
          filtered,
          scans.length === 0
            ? 'No scans in your scope yet.'
            : `No scans match these filters. Try another date, or All time.`,
        ),
      );
    };
    term.addEventListener('input', draw);
    fromInput.addEventListener('change', () => {
      // Mirror a single-day range onto the stepper; a real range leaves it alone.
      if (fromInput.value && fromInput.value === toInput.value) dayInput.value = fromInput.value;
      onFilter();
    });
    toInput.addEventListener('change', onFilter);
    repSelect.addEventListener('change', onFilter);
    outletSelect.addEventListener('change', onFilter);

    // Two views of the same page: the scan records themselves, and the per-rep
    // count of SIM cards opened. The rep table used to live on Regional Outlets;
    // it belongs here, next to the records it summarises.
    const sims = simsRows;

    const recordsPanel = h('div', {},
      h(
        'div',
        { class: 'records-facts' },
        h('div', { class: 'fact' }, h('span', {}, 'Visible scans'), h('strong', { class: 'num' }, String(scans.length))),
        h('div', { class: 'fact' }, h('span', {}, 'Today'), h('strong', { class: 'num' }, String(todayCount))),
        h('div', { class: 'fact' }, h('span', {}, 'Months covered'), h('strong', { class: 'num' }, String(months.length)), h('small', {}, months.slice(0, 2).join(', ') || '—')),
      ),
      h(
        'div',
        { class: 'panel records-panel' },
        h(
          'div',
          { class: 'records-search-row' },
          h('div', { class: 'search' }, icon('search', 16, 'ico', true), term),
          countSlot,
          h(
            'button',
            { class: 'btn secondary sm', type: 'button', onclick: resetFilters },
            'Reset filters',
          ),
        ),
        h(
          'div',
          { class: 'quick-dates', role: 'group', 'aria-label': 'Quick date ranges' },
          ...presetDefs.map(([label, range]) => {
            const button = h(
              'button',
              { class: 'chip', type: 'button', 'aria-pressed': 'false', onclick: () => { const [f, t] = range(); setRange(f, t); } },
              label,
            );
            presetButtons.set(label, button);
            return button;
          }),
        ),
        h(
          'div',
          { class: 'records-filters' },
          h('label', { class: 'filter' }, h('span', {}, 'Day'), dayStepper),
          h(
            'label',
            { class: 'filter' },
            h('span', {}, 'Date range'),
            h('div', { class: 'range-pair' }, fromInput, h('span', { 'aria-hidden': 'true' }, 'to'), toInput),
          ),
          h('label', { class: 'filter' }, h('span', {}, 'Sales rep'), repSelect),
          h('label', { class: 'filter' }, h('span', {}, 'Outlet'), outletSelect),
        ),
        tableSlot,
      ),
    );
    const simsPanel = h(
      'div',
      { style: { display: 'none' } },
      h(
        'div',
        { class: 'panel' },
        h('h2', { style: { margin: '0 0 4px', fontSize: '16px' } }, 'SIM cards opened by sales rep'),
        h(
          'p',
          { class: 'sub', style: { margin: '0 0 12px' } },
          'Today ' + sims.reduce((s, r) => s + Number(r.sims_today ?? 0), 0) +
            ' · this month ' + sims.reduce((s, r) => s + Number(r.sims_month ?? 0), 0) +
            ' · every rep in your scope',
        ),
        table(
          [
            {
              label: 'Sales rep',
              value: (r) =>
                h(
                  'div',
                  {},
                  h('div', { class: 'cell-strong' }, r.full_name || r.username),
                  h('div', { class: 'cell-sub' }, r.team_leader_name ?? '—'),
                ),
            },
            { label: 'Outlet', value: (r) => r.outlet_name ?? '—' },
            { label: 'Today', value: (r) => String(r.sims_today ?? 0) },
            { label: 'This month', value: (r) => String(r.sims_month ?? 0) },
            { label: 'Total', value: (r) => String(r.sims_total ?? 0) },
            {
              label: 'Last scan',
              value: (r) =>
                r.last_scan_at ? new Date(r.last_scan_at).toLocaleDateString() : 'never',
            },
          ],
          sims,
          'No SIM cards recorded in your scope yet.',
        ),
      ),
    );

    const tabBar = h('div', { class: 'segment', style: { margin: '4px 0 18px' } });
    const tabButtons = [];
    const selectTab = (value) => {
      recordsPanel.style.display = value === 'records' ? '' : 'none';
      simsPanel.style.display = value === 'sims' ? '' : 'none';
      for (const button of tabButtons) {
        button.classList.toggle('active', button.dataset.tab === value);
      }
    };
    const tabButton = (value, label) => {
      const button = h('button', { class: 'seg', type: 'button', onclick: () => selectTab(value) }, label);
      button.dataset.tab = value;
      tabButtons.push(button);
      tabBar.append(button);
      return button;
    };
    tabButton('records', 'Scan records');
    tabButton('sims', 'SIM cards by rep');
    selectTab('records');

    // Sales rep scan flow: camera -> ICCID -> customer form -> back to camera.
    const scanCard = async () => {
      const iccid = await openIccidScanner();
      if (!iccid) return;
      await openAddRecord({
        profile,
        onSaved: reload,
        initialIccid: iccid,
        scanFlow: true,
        onScanAnother: scanCard,
      });
    };

    mount(
      root,
      h(
        'div',
        {},
        noRegionNotice(profile),
        h(
          'div',
          { class: 'page-head' },
          h(
            'div',
            {},
            h('div', { class: 'crumbs' }, 'Workspace / Scan records'),
            h('h1', {}, 'Scan records'),
            h(
              'p',
              { class: 'sub' },
              `${scans.length} scans in your scope, newest first. Add, edit or export customer registrations below.`,
            ),
          ),
          h(
            'div',
            { class: 'page-actions', style: { display: 'flex', gap: '8px' } },
            profile.role === 'sales_rep'
              ? h(
                  'button',
                  { class: 'btn scan-cta', type: 'button', onclick: () => scanCard() },
                  icon('scan', 20, 'ico', true),
                  'Scan card',
                )
              : null,
            h(
              'button',
              {
                class: profile.role === 'sales_rep' ? 'btn secondary' : 'btn',
                type: 'button',
                onclick: () =>
                  openAddRecord({ profile, onSaved: reload }),
              },
              icon('plus', 16, 'ico', true),
              'Add record',
            ),
            h(
              'button',
              {
                class: 'btn secondary',
                type: 'button',
                onclick: () => {
                  // Export exactly what the table shows, filters included.
                  exportExcel(applyFilters(scans));
                },
              },
              icon('download', 16, 'ico', true),
              'Export Excel',
            ),
            // Rarely used, so it lives here rather than in the sidebar.
            canDelete
              ? h(
                  'button',
                  {
                    class: 'btn secondary',
                    type: 'button',
                    title: 'Records that were deleted, and by whom',
                    onclick: () => go?.('audit'),
                  },
                  icon('trash', 15, 'ico', true),
                  'Deleted',
                )
              : null,
          ),
        ),
        tabBar,
        recordsPanel,
        simsPanel,
      ),
    );
    draw();
    try {
      if (sessionStorage.getItem('sim-scan-next') === '1') {
        sessionStorage.removeItem('sim-scan-next');
        scanCard();
      }
    } catch (_) {}
  } catch (error) {
    mount(root, h('div', { class: 'panel' }, h('h1', {}, 'Scan Records'), banner('error', errorText(error))));
  }
}

/**
 * Phone number rules, mirroring the database constraints (schema v8).
 *   primary : 071 followed by 7 digits (10 total)     0716736063
 *   backup  : 10 digits starting 090, 061 or 063      0905736063
 * The database is the authority; these just produce a readable message instead
 * of a constraint violation.
 */
const PRIMARY_RE = /^071[0-9]{7}$/;
const SECONDARY_RE = /^(090[0-9]{7}|061[0-9]{7}|063[0-9]{7})$/;

function checkNumbers(primary, secondary) {
  if (!PRIMARY_RE.test(primary)) {
    return 'Primary number must be 071 followed by 7 digits (for example 0716736063).';
  }
  if (!SECONDARY_RE.test(secondary)) {
    return 'Backup number must be 10 digits starting 090, 061 or 063 (for example 0905736063).';
  }
  return null;
}

/* ========================================================================== */
/*  Add record by hand                                                        */
/* ========================================================================== */

/**
 * Files a scan from the office: a damaged SIM, or a scan that was missed in
 * the field.
 *
 * "Recorded by" defaults to the signed-in user and offers whoever they may
 * file for:
 *   admin        anyone
 *   supervisor   their zone
 *   counter manager  their outlet
 *   sales rep    only themselves
 *
 * That rule is enforced in Postgres (scans_insert + scans_before_write), not
 * here — this dropdown only spares you from an error message. The location is
 * derived from the chosen person, never from the caller.
 */
async function openAddRecord({ profile, onSaved, initialIccid = '', scanFlow = false, onScanAnother = null }) {
  const iccid = h('input', { type: 'text', required: true, value: initialIccid || '', placeholder: '8925... (20 digits, starts 89)', autocomplete: 'off' });
  const customer = h('input', { type: 'text', required: true, placeholder: 'Customer name', autocomplete: 'off' });
  const primary = h('input', { type: 'text', required: true, placeholder: 'Primary number (Amtel)', autocomplete: 'off' });
  const secondary = h('input', { type: 'text', required: true, placeholder: 'Backup number (Golis/Hormuud/Telesom)', autocomplete: 'off' });
  const status = h('div', {});
  const submit = h('button', { class: 'btn', type: 'submit' }, 'Save record');
  let saveAgain = false;
  const againBtn = scanFlow
    ? h('button', { class: 'btn secondary', type: 'button', onclick: () => { saveAgain = true; submit.disabled = true; againBtn.disabled = true; form.requestSubmit(); } }, 'Save and scan another')
    : null;

  // Who can this person file for? RLS on `users` already limits the list.
  const who = h('select', { required: true, 'aria-label': 'Recorded by' });
  let users = [];
  if (profile.role !== 'sales_rep') {
    try {
      users = await fetchUsers();
    } catch (error) {
      users = [];
      status.replaceChildren(banner('error', `Could not load the people list: ${error.message}`));
    }
  }
  const self = { id: profile.user_id, full_name: profile.full_name || profile.username, username: profile.username, outlet_id: profile.outlet_id };
  // Only people who have an outlet can be recorded: the card belongs to their outlet.
  // The list also follows the caller's scope (v113): counter manager = his outlet,
  // supervisor = his region, admin = everyone. Someone without an outlet (admin,
  // supervisor) is not offered as 'me'.
  const choices = (profile.role === 'sales_rep' ? [self] : [self, ...users.filter((u) => u.id !== self.id && u.active)])
    .filter((u) => {
      if (!u.outlet_id) return false;                       // the record belongs to the person's outlet
      if (u.id === self.id) return true;
      if (profile.role === 'team_leader') return u.outlet_id === profile.outlet_id;  // own outlet
      if (profile.role === 'supervisor') return u.region_id === profile.region_id;   // own region
      return profile.role === 'admin';                                            // admin: everyone
    });
  who.replaceChildren(
    ...choices.map((u) => h('option', { value: u.id, selected: u.id === self.id },
      u.id === self.id ? `${u.full_name} (me)` : (u.full_name || u.username))),
  );
  if (!choices.length) {
    status.replaceChildren(banner('error', 'No one with an outlet is available for you to record for. Ask an admin to give the person an outlet first.'));
    submit.disabled = true;
  }

  const dialog = h(
    'div',
    { class: 'modal', role: 'dialog', 'aria-modal': 'true' },
    h('div', { class: 'modal-head' }, h('h2', {}, 'Add record')),
    h(
      'form',
      {
        onsubmit: async (event) => {
          event.preventDefault();
          status.replaceChildren();
          submit.disabled = true;

          const digits = (v) => String(v ?? '').replace(/\D/g, '');
          const cleanIccid = digits(iccid.value);
          if (!isIccid(cleanIccid)) {
            status.replaceChildren(
              banner('error', 'ICCID must be 20 digits, start with 89 and have a valid check digit.'),
            );
            submit.disabled = false;
            return;
          }
          const numberError = checkNumbers(digits(primary.value), digits(secondary.value));
          if (numberError) {
            status.replaceChildren(banner('error', numberError));
            submit.disabled = false;
            return;
          }

          try {
            unwrap(
              await supabase()
                .from('scans')
                .insert({
                  iccid: cleanIccid,
                  customer_name: customer.value.trim(),
                  primary_number: digits(primary.value),
                  secondary_number: digits(secondary.value),
                  sales_rep_id: who.value,
                })
                .select(),
            );
            const again = saveAgain;
            saveAgain = false;
            close();
            await onSaved?.();
            if (again && onScanAnother) await onScanAnother();
          } catch (error) {
            const message = String(error.message ?? error);
            status.replaceChildren(
              banner(
                'error',
                /duplicate key/i.test(message)
                  ? 'That ICCID is already recorded.'
                  : message,
              ),
            );
            submit.disabled = false;
            if (againBtn) againBtn.disabled = false;
          }
        },
      },
      status,
      h(
        'div',
        { class: 'form-grid single-col' },
        field('ICCID', iccid, 'Printed on the SIM. Cannot be changed later.'),
        field('Customer name', customer),
        field('Primary number (Amtel)', primary),
        field('Backup number (Golis/Hormuud/Telesom)', secondary),
        field('Recorded by', who, "Counts towards this person's records"),
      ),
      h(
        'div',
        { class: 'modal-actions' },
        h('button', { class: 'btn secondary', type: 'button', onclick: () => close() }, 'Cancel'),
        againBtn,
        submit,
      ),
    ),
  );

  const overlay = h('div', { class: 'modal-overlay', onclick: (e) => e.target === overlay && close() }, dialog);
  const onKey = (e) => { if (e.key === 'Escape') close(); };
  function close() {
    document.removeEventListener('keydown', onKey);
    overlay.remove();
  }
  document.addEventListener('keydown', onKey);
  document.body.append(overlay);
  iccid.focus();
}

/* ========================================================================== */
/*  Delete a scan                                                             */
/* ========================================================================== */

/**
 * Removes a scan for everyone.
 *
 * The `scans_delete` policy is the real gate (admin anywhere, supervisor in
 * their zone, counter manager in their outlet); this dialog exists so a misclick
 * cannot destroy a record. A sales rep never sees the button.
 */
function confirmDeleteScan(scan, { onDeleted }) {
  const status = h('div', {});
  const deleteBtn = h(
    'button',
    { class: 'btn', type: 'button', style: { background: 'var(--red, #d93025)' } },
    'Delete record',
  );

  const dialog = h(
    'div',
    { class: 'modal', role: 'dialog', 'aria-modal': 'true', 'aria-labelledby': 'del-title' },
    h(
      'div',
      { class: 'modal-head' },
      h(
        'div',
        {},
        h('h2', { id: 'del-title' }, 'Delete this record?'),
        h('p', { class: 'cell-sub mono' }, scan.iccid),
      ),
    ),
    h(
      'div',
      { style: { padding: '4px 2px 10px' } },
      status,
      h('p', { style: { margin: '0 0 6px' } },
        `${scan.customer_name} · recorded by ${scan.sales_rep_name ?? 'unknown'}`),
      h('p', { class: 'cell-sub', style: { margin: 0 } },
        'Removed for everyone, including reports. This cannot be undone.'),
    ),
    h(
      'div',
      { class: 'modal-actions' },
      h('button', { class: 'btn secondary', type: 'button', onclick: () => close() }, 'Cancel'),
      deleteBtn,
    ),
  );

  const overlay = h('div', { class: 'modal-overlay', onclick: (e) => e.target === overlay && close() }, dialog);
  const onKey = (e) => { if (e.key === 'Escape') close(); };
  function close() {
    document.removeEventListener('keydown', onKey);
    overlay.remove();
  }
  document.addEventListener('keydown', onKey);
  document.body.append(overlay);

  deleteBtn.addEventListener('click', async () => {
    deleteBtn.disabled = true;
    deleteBtn.replaceChildren(h('span', { class: 'spin' }), document.createTextNode('Deleting…'));
    try {
      await deleteScan(scan.id);
      close();
      await onDeleted?.();
    } catch (error) {
      status.replaceChildren(banner('error', errorText(error)));
      deleteBtn.disabled = false;
      deleteBtn.replaceChildren(document.createTextNode('Delete record'));
    }
  });
}

/* ========================================================================== */
/*  Edit a scan                                                               */
/* ========================================================================== */

/**
 * Corrects the customer details of an existing record.
 *
 * The ICCID is shown but not editable: it identifies the physical SIM, and
 * changing it would silently merge two different cards. The rep and the
 * outlet/region/zone are also fixed -- they were stamped when the scan was
 * filed, and history must stay truthful about who recorded what and where.
 *
 * Who may edit is enforced by the `scans_update` policy: admin anywhere,
 * supervisor in their zone, counter manager in their outlet, a rep on their own.
 */
function openEditScan(scan, { onSaved }) {
  const customer = h('input', { type: 'text', required: true, value: scan.customer_name ?? '' });
  const primary = h('input', { type: 'text', required: true, value: scan.primary_number ?? '' });
  const secondary = h('input', { type: 'text', required: true, value: scan.secondary_number ?? '' });
  const status = h('div', {});
  const submit = h('button', { class: 'btn', type: 'submit' }, 'Save changes');

  const dialog = h(
    'div',
    { class: 'modal', role: 'dialog', 'aria-modal': 'true' },
    h('div', { class: 'modal-head' },
      h('div', {},
        h('h2', {}, 'Edit record'),
        h('p', { class: 'cell-sub' }, `${scan.iccid} · ${scan.sales_rep_name ?? ''}`),
      ),
    ),
    h(
      'form',
      {
        onsubmit: async (event) => {
          event.preventDefault();
          status.replaceChildren();
          submit.disabled = true;
          const digits = (v) => String(v ?? '').replace(/\D/g, '');
          const numberError = checkNumbers(digits(primary.value), digits(secondary.value));
          if (numberError) {
            status.replaceChildren(banner('error', numberError));
            submit.disabled = false;
            return;
          }
          try {
            unwrap(
              await supabase()
                .from('scans')
                .update({
                  customer_name: customer.value.trim(),
                  primary_number: digits(primary.value),
                  secondary_number: digits(secondary.value),
                })
                .eq('id', scan.id)
                .select(),
            );
            const again = saveAgain;
            saveAgain = false;
            close();
            await onSaved?.();
            if (again && onScanAnother) await onScanAnother();
          } catch (error) {
            status.replaceChildren(banner('error', errorText(error)));
            submit.disabled = false;
            if (againBtn) againBtn.disabled = false;
          }
        },
      },
      status,
      h(
        'div',
        { class: 'form-grid' },
        field('ICCID', h('input', { type: 'text', value: scan.iccid, disabled: true }), 'Identifies the SIM and cannot be changed'),
        field('Customer name', customer),
        field('Primary number (Amtel)', primary),
        field('Backup number (Golis/Hormuud/Telesom)', secondary),
        field('Recorded by', h('input', { type: 'text', value: scan.sales_rep_name ?? '—', disabled: true }), 'Fixed when the scan was filed'),
        field('Outlet', h('input', { type: 'text', value: scan.outlet_name ?? '—', disabled: true }), 'Fixed when the scan was filed'),
      ),
      h(
        'div',
        { class: 'modal-actions' },
        h('button', { class: 'btn secondary', type: 'button', onclick: () => close() }, 'Cancel'),
        againBtn,
        submit,
      ),
    ),
  );

  const overlay = h('div', { class: 'modal-overlay', onclick: (e) => e.target === overlay && close() }, dialog);
  const onKey = (e) => { if (e.key === 'Escape') close(); };
  function close() {
    document.removeEventListener('keydown', onKey);
    overlay.remove();
  }
  document.addEventListener('keydown', onKey);
  document.body.append(overlay);
  customer.focus();
}

function field(text, input, hint) {
  return h('label', { class: 'field' }, h('span', {}, text), input, hint ? h('span', { class: 'field-hint' }, hint) : null);
}

/**
 * Excel export matching the team's existing report:
 *   No | Name | Sales Rep | ICC ID | Golis Num | Amtel Num | Status | plan
 *
 * Dark blue header with white bold text, frozen header row, autofilter,
 * thin bottom borders, centred IDs. "Status" and "plan" are exported empty:
 * they are filled in after export, and inventing values would be worse than a
 * blank cell.
 */
async function exportExcel(rows) {
  const ExcelJS = (await import('exceljs')).default;

  // A card reported damaged keeps its record but is not part of the customer
  // report / Excel file.
  const live = rows.filter((r) => !r.card_damaged);

  const wb = new ExcelJS.Workbook();
  wb.creator = 'SIM Management System';
  wb.created = new Date();
  const ws = wb.addWorksheet('Customers');
  ws.views = [{ state: 'frozen', ySplit: 1 }];

  const headers = ['No', 'Name', 'Sales Rep', 'ICC ID', 'Golis Num', 'Amtel Num', 'Status', 'plan'];
  const widths = [6, 34, 28, 16, 16, 16, 12, 10];
  headers.forEach((label, i) => {
    ws.getColumn(i + 1).width = widths[i];
  });

  // Header as a plain row, no column-level styles: Excel can sort/filter the
  // result. Earlier files mixed column styles with autofilter and Excel
  // complained when sorting.
  const headerRow = ws.addRow(headers);
  headerRow.height = 24;
  for (let c = 1; c <= headers.length; c++) {
    const cell = headerRow.getCell(c);
    cell.font = { bold: true, size: 11, color: { argb: 'FFFFFFFF' } };
    cell.fill = { type: 'pattern', pattern: 'solid', fgColor: { argb: 'FF1F4E78' } };
    cell.alignment = { vertical: 'middle', horizontal: 'center' };
    cell.border = { bottom: { style: 'thin' } };
  }

  live.forEach((r, i) => {
    const row = ws.addRow([
      i + 1,
      String(r.customer_name ?? ''),
      String(r.sales_rep_name ?? ''),
      String(r.iccid ?? ''),
      String(r.secondary_number ?? ''),
      String(r.primary_number ?? ''),
      '',
      '',
    ]);
    for (let c = 1; c <= headers.length; c++) {
      const cell = row.getCell(c);
      cell.font = { size: 11 };
      cell.border = { bottom: { style: 'thin' } };
      cell.alignment = c === 2 || c === 3 ? { horizontal: 'left' } : { horizontal: 'center' };
      if (c >= 4 && c <= 6) cell.numFmt = '@';
    }
  });

  const lastRow = Math.max(live.length + 1, 1);
  ws.autoFilter = { from: 'A1', to: 'H' + lastRow };

  const buffer = await wb.xlsx.writeBuffer();
  const blob = new Blob([buffer], {
    type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  });
  const url = URL.createObjectURL(blob);
  const a = h('a', {
    href: url,
    download: `customers_${new Date().toISOString().slice(0, 10)}.xlsx`,
  });
  document.body.append(a);
  a.click();
  a.remove();
  URL.revokeObjectURL(url);
}


