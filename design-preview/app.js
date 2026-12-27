const RECORDS = [
  { iccid: "8925201000481920411", imsi: "637010048192041", outlet: "Bari Central Hub", batch: "BR-2026-12A", status: "assigned", updated: "12:41", operator: "A. Farah" },
  { iccid: "8925201000481920412", imsi: "637010048192042", outlet: "Qardho North", batch: "BR-2026-12A", status: "ready", updated: "12:38", operator: "M. Warsame" },
  { iccid: "8925201000481920413", imsi: "637010048192043", outlet: "Bosaso Port Desk", batch: "BR-2026-12A", status: "pending", updated: "12:15", operator: "H. Ali" },
  { iccid: "8925201000481920414", imsi: "637010048192044", outlet: "Iskushuban Point", batch: "BR-2026-11C", status: "flagged", updated: "11:52", operator: "S. Omar" },
  { iccid: "8925201000481920415", imsi: "637010048192045", outlet: "Bari Central Hub", batch: "BR-2026-12B", status: "assigned", updated: "11:30", operator: "A. Farah" },
  { iccid: "8925201000481920416", imsi: "637010048192046", outlet: "Caluula Station", batch: "BR-2026-12B", status: "ready", updated: "10:49", operator: "F. Hassan" }
];

const BATCHES = [
  { id: "BR-2026-12A", range: "8925201000481920001 – 0500", total: 500, ready: 140, assigned: 342, flagged: 2, received: "2026-12-24" },
  { id: "BR-2026-12B", range: "8925201000481920501 – 1500", total: 1000, ready: 620, assigned: 376, flagged: 4, received: "2026-12-26" },
  { id: "BR-2026-11C", range: "8925201000481918001 – 2000", total: 2000, ready: 410, assigned: 1582, flagged: 8, received: "2026-11-19" },
  { id: "BR-2026-11B", range: "8925201000481916001 – 1320", total: 1320, ready: 770, assigned: 550, flagged: 0, received: "2026-11-08" }
];

const OUTLETS = [
  { name: "Bari Central Hub", code: "OUT-01", stock: 840, assigned: 612, pending: 24, status: "ok" },
  { name: "Bosaso Port Desk", code: "OUT-02", stock: 510, assigned: 418, pending: 40, status: "ok" },
  { name: "Qardho North", code: "OUT-03", stock: 390, assigned: 295, pending: 12, status: "ok" },
  { name: "Iskushuban Point", code: "OUT-04", stock: 185, assigned: 142, pending: 18, status: "warn" },
  { name: "Caluula Station", code: "OUT-05", stock: 260, assigned: 198, pending: 0, status: "ok" },
  { name: "Alula Desk", code: "OUT-06", stock: 140, assigned: 96, pending: 15, status: "warn" }
];

const REQUESTS = [
  { id: "REQ-409", outlet: "Bosaso Port Desk", qty: 120, requestedBy: "H. Ali", date: "Today, 11:40", status: "pending" },
  { id: "REQ-408", outlet: "Qardho North", qty: 80, requestedBy: "M. Warsame", date: "Today, 09:15", status: "pending" },
  { id: "REQ-407", outlet: "Iskushuban Point", qty: 48, requestedBy: "S. Omar", date: "Yesterday", status: "pending" },
  { id: "REQ-406", outlet: "Bari Central Hub", qty: 200, requestedBy: "A. Farah", date: "2026-12-25", status: "approved" }
];

const STATUS_META = {
  ready: { label: "Ready", cls: "status-tag--ready" },
  assigned: { label: "Assigned", cls: "status-tag--ok" },
  pending: { label: "Pending", cls: "status-tag--warn" },
  flagged: { label: "Flagged", cls: "status-tag--err" },
  approved: { label: "Approved", cls: "status-tag--ok" },
  held: { label: "On hold", cls: "status-tag--err" }
};

const VIEW_HEADERS = {
  overview: ["Bari Region overview", "Live ICCID and IMSI stock across 18 regional outlets"],
  inventory: ["SIM inventory", "Batch allocations, ICCID ranges, and regional stock counts"],
  records: ["Scan records", "Individual ICCID and IMSI scan history and verification status"],
  outlets: ["Regional outlets", "Active distribution desks and current stock balances"],
  requests: ["Stock requests", "Pending outlet allocation requests awaiting review"],
  batch: ["Batch import", "Upload and validate ICCID/IMSI CSV manifests"],
  audit: ["Audit log", "Chronological trail of allocations, scans, and role changes"],
  reports: ["Regional reports", "Summary exports for Bari Region operations"],
  users: ["Users & roles", "Regional supervisors, outlet leads, and field scanners"],
  settings: ["Console settings", "Region scope, ICCID/IMSI validation, and sync preferences"]
};

const AUDIT_LOGS = [
  { time: "12:41", actor: "A. Farah", action: "Assigned 40 SIMs", target: "Bari Central Hub (BR-2026-12A)" },
  { time: "12:15", actor: "H. Ali", action: "Submitted stock request", target: "REQ-409 (120 SIMs)" },
  { time: "11:52", actor: "System", action: "Flagged IMSI mismatch", target: "8925201000481920414" },
  { time: "10:30", actor: "M. Warsame", action: "Verified batch manifest", target: "BR-2026-12B (1,000 SIMs)" }
];

const USERS = [
  { name: "A. Farah", role: "Regional Supervisor", outlet: "Bari Central Hub", status: "ok" },
  { name: "H. Ali", role: "Outlet Lead", outlet: "Bosaso Port Desk", status: "ok" },
  { name: "M. Warsame", role: "Outlet Lead", outlet: "Qardho North", status: "ok" },
  { name: "S. Omar", role: "Field Scanner", outlet: "Iskushuban Point", status: "warn" }
];

let currentView = "overview";
let activeFilter = "all";
let searchQuery = "";

const viewContainer = document.getElementById("view-container");
const drawer = document.getElementById("detail-drawer");
const backdrop = document.getElementById("drawer-backdrop");
const drawerContent = document.getElementById("drawer-content");

function renderLedgerSection(showMetrics = false) {
  const q = searchQuery.trim().toLowerCase();
  const filtered = RECORDS.filter((r) => {
    const matchesStatus = activeFilter === "all" || r.status === activeFilter;
    const matchesQuery =
      !q ||
      r.iccid.toLowerCase().includes(q) ||
      r.imsi.toLowerCase().includes(q) ||
      r.outlet.toLowerCase().includes(q) ||
      r.batch.toLowerCase().includes(q);
    return matchesStatus && matchesQuery;
  });

  const rowsHtml = filtered
    .map((r) => {
      const meta = STATUS_META[r.status];
      return `
        <tr data-iccid="${r.iccid}" tabindex="0">
          <td class="mono-id">${r.iccid}</td>
          <td class="mono-id">${r.imsi}</td>
          <td>${r.outlet}</td>
          <td class="mono-id">${r.batch}</td>
          <td><span class="status-tag ${meta.cls}">${meta.label}</span></td>
          <td>${r.updated}</td>
        </tr>
      `;
    })
    .join("");

  return `
    ${showMetrics ? `
      <section class="metrics-grid" aria-label="Regional summary">
        <div class="metric-card"><span class="metric-label">Total SIMs in registry</span><span class="metric-value">4,820</span><span class="metric-delta">+140 vs last week</span></div>
        <div class="metric-card"><span class="metric-label">Ready for allocation</span><span class="metric-value">1,940</span><span class="metric-delta">40.2% of regional stock</span></div>
        <div class="metric-card"><span class="metric-label">Assigned to outlets</span><span class="metric-value">2,618</span><span class="metric-delta">Across 18 active outlets</span></div>
        <div class="metric-card"><span class="metric-label">Flagged mismatches</span><span class="metric-value">14</span><span class="metric-delta">3 fewer vs yesterday</span></div>
      </section>
      <section class="panel" aria-label="Stock allocation breakdown">
        <div class="panel-header"><h2 class="panel-title">Stock allocation</h2><span class="panel-meta">Updated 2 minutes ago</span></div>
        <div class="allocation-bar" role="img" aria-label="40% ready, 54% assigned, 5% pending, 1% flagged">
          <div class="alloc-seg--ready" style="width: 40.2%"></div>
          <div class="alloc-seg--assigned" style="width: 54.3%"></div>
          <div class="alloc-seg--pending" style="width: 5.1%"></div>
          <div class="alloc-seg--flagged" style="width: 0.4%"></div>
        </div>
        <div class="allocation-legend">
          <span class="legend-item"><span class="dot dot--accent"></span>Ready <strong>1,940</strong></span>
          <span class="legend-item"><span class="dot"></span>Assigned <strong>2,618</strong></span>
          <span class="legend-item"><span class="dot dot--warn"></span>Pending request <strong>248</strong></span>
          <span class="legend-item"><span class="dot dot--err"></span>Flagged <strong>14</strong></span>
        </div>
      </section>
    ` : ""}
    <section aria-label="SIM records ledger">
      <div class="toolbar" style="margin-bottom: 12px">
        <div class="search-box">
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round">
            <circle cx="11" cy="11" r="8" />
            <line x1="21" y1="21" x2="16.65" y2="16.65" />
          </svg>
          <input type="search" class="search-input" id="search-input" value="${searchQuery}" placeholder="Search ICCID, IMSI, or outlet" aria-label="Search ICCID, IMSI, or outlet" />
        </div>
        <div class="filter-pills" role="group" aria-label="Filter by status">
          ${["all", "ready", "assigned", "pending", "flagged"]
            .map((f) => `<button class="pill ${activeFilter === f ? "is-active" : ""}" data-filter="${f}" type="button">${f[0].toUpperCase() + f.slice(1)}</button>`)
            .join("")}
        </div>
      </div>
      <div class="table-wrap">
        <table>
          <thead><tr><th>ICCID</th><th>IMSI</th><th>Outlet</th><th>Batch</th><th>Status</th><th>Updated</th></tr></thead>
          <tbody id="records-body">${rowsHtml}</tbody>
        </table>
      </div>
    </section>
  `;
}

function renderInventoryView() {
  return `
    <section class="metrics-grid">
      <div class="metric-card"><span class="metric-label">Active batches</span><span class="metric-value">4</span><span class="metric-delta">4,820 total SIMs</span></div>
      <div class="metric-card"><span class="metric-label">Unassigned pool</span><span class="metric-value">1,940</span><span class="metric-delta">Available for dispatch</span></div>
      <div class="metric-card"><span class="metric-label">Dispatched this month</span><span class="metric-value">1,120</span><span class="metric-delta">Across 14 batches</span></div>
      <div class="metric-card"><span class="metric-label">Quarantined SIMs</span><span class="metric-value">14</span><span class="metric-delta">Pending audit</span></div>
    </section>
    <div class="table-wrap">
      <table>
        <thead><tr><th>Batch ID</th><th>ICCID Range</th><th>Total</th><th>Ready</th><th>Assigned</th><th>Flagged</th><th>Received</th></tr></thead>
        <tbody>
          ${BATCHES.map((b) => `
            <tr>
              <td class="mono-id">${b.id}</td>
              <td class="mono-id">${b.range}</td>
              <td class="mono-id">${b.total}</td>
              <td class="mono-id">${b.ready}</td>
              <td class="mono-id">${b.assigned}</td>
              <td class="mono-id">${b.flagged}</td>
              <td>${b.received}</td>
            </tr>
          `).join("")}
        </tbody>
      </table>
    </div>
  `;
}

function renderOutletsView() {
  return `
    <div class="outlets-grid">
      ${OUTLETS.map((o) => `
        <article class="outlet-card">
          <div class="outlet-head">
            <div>
              <h3 class="outlet-name">${o.name}</h3>
              <span class="outlet-code">${o.code}</span>
            </div>
            <span class="dot ${o.status === "warn" ? "dot--warn" : ""}" title="${o.status === "warn" ? "Low stock" : "Healthy"}"></span>
          </div>
          <div class="outlet-stats">
            <div><div class="outlet-stat-label">In stock</div><div class="outlet-stat-val">${o.stock}</div></div>
            <div><div class="outlet-stat-label">Assigned</div><div class="outlet-stat-val">${o.assigned}</div></div>
            <div><div class="outlet-stat-label">Pending</div><div class="outlet-stat-val">${o.pending}</div></div>
          </div>
        </article>
      `).join("")}
    </div>
  `;
}

function renderRequestsView() {
  return `
    <div class="table-wrap">
      <table>
        <thead><tr><th>Request</th><th>Outlet</th><th>Quantity</th><th>Requested by</th><th>Date</th><th>Status</th><th>Action</th></tr></thead>
        <tbody>
          ${REQUESTS.map((req) => {
            const meta = STATUS_META[req.status];
            return `
              <tr>
                <td class="mono-id">${req.id}</td>
                <td>${req.outlet}</td>
                <td class="mono-id">${req.qty}</td>
                <td>${req.requestedBy}</td>
                <td>${req.date}</td>
                <td><span class="status-tag ${meta.cls}">${meta.label}</span></td>
                <td>
                  ${req.status === "pending" ? `
                    <div class="action-row">
                      <button class="btn btn--primary btn--sm" data-req-action="approved" data-req-id="${req.id}" type="button">Approve</button>
                      <button class="btn btn--sm" data-req-action="held" data-req-id="${req.id}" type="button">Hold</button>
                    </div>
                  ` : `<span style="color: var(--ink-muted); font-size: 12.5px">Reviewed</span>`}
                </td>
              </tr>
            `;
          }).join("")}
        </tbody>
      </table>
    </div>
  `;
}

function renderBatchView() {
  return `
    <section class="panel">
      <div class="panel-header"><h2 class="panel-title">Import ICCID / IMSI manifest</h2><span class="panel-meta">CSV or TSV, max 5,000 rows</span></div>
      <p style="margin: 0 0 16px; color: var(--ink-secondary)">Select a batch file to validate ICCID check digits and IMSI prefixes before committing to regional inventory.</p>
      <div class="action-row">
        <button class="btn btn--primary" type="button">Choose manifest file</button>
        <button class="btn" type="button">Download template</button>
      </div>
    </section>
  `;
}

function renderAuditView() {
  return `
    <div class="table-wrap">
      <table>
        <thead><tr><th>Time</th><th>Actor</th><th>Action</th><th>Target</th></tr></thead>
        <tbody>
          ${AUDIT_LOGS.map((l) => `<tr><td class="mono-id">${l.time}</td><td>${l.actor}</td><td>${l.action}</td><td class="mono-id">${l.target}</td></tr>`).join("")}
        </tbody>
      </table>
    </div>
  `;
}

function renderReportsView() {
  return `
    <div class="outlets-grid">
      <article class="outlet-card">
        <h3 class="outlet-name">Weekly stock reconciliation</h3>
        <p style="margin: 0; color: var(--ink-secondary); font-size: 13px">Ready, assigned, and flagged counts across all 18 outlets.</p>
        <button class="btn btn--sm" type="button">Export CSV</button>
      </article>
      <article class="outlet-card">
        <h3 class="outlet-name">Outlet dispatch ledger</h3>
        <p style="margin: 0; color: var(--ink-secondary); font-size: 13px">Batch-by-batch transfers and operator sign-offs.</p>
        <button class="btn btn--sm" type="button">Export CSV</button>
      </article>
      <article class="outlet-card">
        <h3 class="outlet-name">Flagged mismatch report</h3>
        <p style="margin: 0; color: var(--ink-secondary); font-size: 13px">Quarantined ICCID/IMSI pairs awaiting audit.</p>
        <button class="btn btn--sm" type="button">Export CSV</button>
      </article>
    </div>
  `;
}

function renderUsersView() {
  return `
    <div class="table-wrap">
      <table>
        <thead><tr><th>Name</th><th>Role</th><th>Assigned outlet</th><th>Status</th></tr></thead>
        <tbody>
          ${USERS.map((u) => `
            <tr>
              <td>${u.name}</td>
              <td>${u.role}</td>
              <td>${u.outlet}</td>
              <td><span class="status-tag ${u.status === "ok" ? "status-tag--ok" : "status-tag--warn"}">${u.status === "ok" ? "Active" : "Review"}</span></td>
            </tr>
          `).join("")}
        </tbody>
      </table>
    </div>
  `;
}

function renderSettingsView() {
  return `
    <section class="panel">
      <div class="panel-header"><h2 class="panel-title">Regional configuration</h2><span class="panel-meta">Bari Region</span></div>
      <dl class="detail-list">
        <dt>Region scope</dt><dd>Bari Region (18 outlets)</dd>
        <dt>ICCID validation</dt><dd>Luhn check digit + 19-digit prefix</dd>
        <dt>IMSI validation</dt><dd>15-digit MCC/MNC (63701)</dd>
        <dt>Realtime sync</dt><dd>Enabled</dd>
      </dl>
    </section>
  `;
}

function renderView() {
  const [title, subtitle] = VIEW_HEADERS[currentView];
  document.getElementById("view-title").textContent = title;
  document.getElementById("view-subtitle").textContent = subtitle;

  if (currentView === "overview") viewContainer.innerHTML = renderLedgerSection(true);
  else if (currentView === "inventory") viewContainer.innerHTML = renderInventoryView();
  else if (currentView === "records") viewContainer.innerHTML = renderLedgerSection(false);
  else if (currentView === "outlets") viewContainer.innerHTML = renderOutletsView();
  else if (currentView === "requests") viewContainer.innerHTML = renderRequestsView();
  else if (currentView === "batch") viewContainer.innerHTML = renderBatchView();
  else if (currentView === "audit") viewContainer.innerHTML = renderAuditView();
  else if (currentView === "reports") viewContainer.innerHTML = renderReportsView();
  else if (currentView === "users") viewContainer.innerHTML = renderUsersView();
  else if (currentView === "settings") viewContainer.innerHTML = renderSettingsView();

  bindViewEvents();
}

function bindViewEvents() {
  const searchInput = document.getElementById("search-input");
  if (searchInput) {
    searchInput.addEventListener("input", (e) => {
      searchQuery = e.target.value;
      renderView();
      const restored = document.getElementById("search-input");
      if (restored) {
        restored.focus();
        restored.setSelectionRange(searchQuery.length, searchQuery.length);
      }
    });
  }

  document.querySelectorAll(".pill[data-filter]").forEach((btn) => {
    btn.addEventListener("click", () => {
      activeFilter = btn.dataset.filter;
      renderView();
    });
  });

  const tbody = document.getElementById("records-body");
  if (tbody) {
    tbody.addEventListener("click", (e) => {
      const row = e.target.closest("tr[data-iccid]");
      if (!row) return;
      const rec = RECORDS.find((r) => r.iccid === row.dataset.iccid);
      if (rec) openDrawer(rec);
    });
  }

  document.querySelectorAll("[data-req-action]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const req = REQUESTS.find((r) => r.id === btn.dataset.reqId);
      if (req) {
        req.status = btn.dataset.reqAction;
        renderView();
      }
    });
  });
}

function openDrawer(record) {
  const meta = STATUS_META[record.status];
  drawerContent.innerHTML = `
    <dt>ICCID</dt><dd class="mono-id">${record.iccid}</dd>
    <dt>IMSI</dt><dd class="mono-id">${record.imsi}</dd>
    <dt>Outlet</dt><dd>${record.outlet}</dd>
    <dt>Batch</dt><dd class="mono-id">${record.batch}</dd>
    <dt>Status</dt><dd><span class="status-tag ${meta.cls}">${meta.label}</span></dd>
    <dt>Operator</dt><dd>${record.operator}</dd>
    <dt>Last updated</dt><dd>${record.updated}</dd>
  `;
  drawer.classList.add("is-open");
  backdrop.classList.add("is-open");
}

function closeDrawer() {
  drawer.classList.remove("is-open");
  backdrop.classList.remove("is-open");
}

document.getElementById("drawer-close").addEventListener("click", closeDrawer);
backdrop.addEventListener("click", closeDrawer);
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape") closeDrawer();
});

document.querySelectorAll(".nav-item[data-view]").forEach((btn) => {
  btn.addEventListener("click", () => {
    document.querySelectorAll(".nav-item[data-view]").forEach((b) => b.classList.remove("is-active"));
    btn.classList.add("is-active");
    currentView = btn.dataset.view;
    renderView();
  });
});

renderView();
