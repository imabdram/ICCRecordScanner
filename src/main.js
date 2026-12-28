import { $, avatar, banner, h, icon, mount, roleName } from './ui.js';
import { SUPABASE_URL } from './config.supabase.js';
import { getSession, isConfigured, signOut, usernameFrom } from './supabase.js';
import {
  fetchPendingCardRequests,
  fetchPendingRequestCount,
  fetchProfile,
  fetchReconciliationCount,
} from './data.js';
import { renderLogin } from './views/login.js';
import { renderDashboard } from './views/dashboard.js';
import { renderRecords } from './views/records.js';
import { renderUsers } from './views/users.js';
import { renderAudit } from './views/audit.js';
import { renderOutlets } from './views/outlets.js';
import { renderInventory } from './views/inventory.js';
import { renderRequests } from './views/requests.js';
import { renderReports } from './views/reports.js';
import { renderSettings } from './views/settings.js';
import { createInstallButton, initPwa } from './pwa.js';


// ---- hover prefetch --------------------------------------------------------
// Resting the pointer over a sidebar item starts its read requests; the short
// read cache in supabase.js then makes the click feel instant.
const PREFETCH = {
  dashboard: ['fetchRepCounts', 'fetchTree', 'fetchPendingCardRequests', 'fetchStockUnassigned', 'fetchRepStockStats', 'fetchOutletPool'],
  records: ['fetchScans', 'fetchScanMismatches', 'fetchScanAssignments', 'fetchRepSimReport'],
  users: ['fetchUsers', 'fetchTree'],
  inventory: ['fetchStockByRep', 'fetchStockByOutlet', 'fetchStockUnassigned', 'fetchStockAssignments', 'fetchWrittenOff', 'fetchUsers', 'fetchRepStockStats'],
  requests: ['fetchPendingCardRequests', 'fetchCardRequests'],
  reports: ['fetchRepSimReport', 'fetchOutletOverview', 'fetchWrittenOff'],
  outlets: ['fetchOutletOverview', 'fetchRepSimReport'],
  audit: ['fetchDeletions'],
  settings: ['fetchTree', 'fetchStockBackups'],
};
let dataModule = null;
function prefetchView(id) {
  const names = PREFETCH[id];
  if (!names) return;
  dataModule ??= import('./data.js');
  dataModule.then((mod) => {
    for (const name of names) {
      try { Promise.resolve(mod[name]?.()).catch(() => {}); } catch (_) { /* prefetch never breaks the page */ }
    }
  }).catch(() => {});
}
const root = $('#app');
// ---- theme (light / dark), remembered per browser -------------------------
const THEME_KEY = 'sim-registry-theme';
const currentTheme = () => (document.documentElement.dataset.theme === 'dark' ? 'dark' : 'light');
const applyTheme = (theme) => {
  document.documentElement.dataset.theme = theme;
  try { localStorage.setItem(THEME_KEY, theme); } catch (_) {}
};

// `roles` limits a nav entry to the roles that can actually read the page.
// Sales reps have no audit page: their RLS policy returns no rows anyway.
const NAV = [
  { id: 'dashboard', label: 'Dashboard', icon: 'dashboard', render: renderDashboard },
  { id: 'records', label: 'Scan Records', icon: 'records', render: renderRecords },
  {
    id: 'outlets',
    label: 'Regional Outlets',
    icon: 'dashboard',
    render: renderOutlets,
    // A counter manager sees one outlet anyway, so a regional roll-up is noise.
    roles: ['admin', 'supervisor'],
  },
  {
    id: 'audit',
    label: 'Deleted records',
    icon: 'trash',
    render: renderAudit,
    roles: ['admin', 'supervisor', 'team_leader'],
    // Reachable from Scan Records, not the sidebar: it is a rare lookup.
    hidden: true,
  },


  {
    id: 'requests',
    label: 'Requests',
    icon: 'records',
    render: renderRequests,
    // A rep asks his own leader; only leaders and admins answer.
    roles: ['admin', 'team_leader'],
  },
  {
    id: 'inventory',
    label: 'Inventory',
    icon: 'records',
    render: renderInventory,
    roles: ['admin', 'supervisor', 'team_leader'],
  },
  {
    id: 'reports',
    label: 'Reports',
    icon: 'download',
    render: renderReports,
    roles: ['admin', 'supervisor', 'team_leader'],
  },
  { id: 'users', label: 'Users & Team', icon: 'users', render: renderUsers },
  { id: 'settings', label: 'Settings', icon: 'key', render: renderSettings },
];

const LOADING = () =>
  h(
    'div',
    { class: 'content' },
    h('div', { class: 'panel' }, h('p', { class: 'muted' }, 'Loading…')),
  );

async function start() {
  if (!isConfigured) {
    mount(
      root,
      h(
        'div',
        { class: 'panel narrow' },
        banner(
          'error',
          'VITE_SUPABASE_URL / VITE_SUPABASE_PUBLISHABLE_KEY are missing from this build. ' +
            'Set them in .env.local (local) or Project Settings â†’ Environment Variables (Vercel), then rebuild.',
        ),
        h('button', { class: 'btn', onclick: () => window.location.reload() }, 'Retry'),
      ),
    );
    return;
  }

  const session = await getSession();
  if (!session) {
    renderLogin(root, () => boot());
    return;
  }
  await boot();
}

async function boot() {
  const session = await getSession();
  if (!session) {
    renderLogin(root, () => boot());
    return;
  }

  // Show the username, not the synthetic address behind it.
  const who = usernameFrom(session?.user?.email ?? '');
  let profile = null;
  let profileError = null;
  try {
    profile = await fetchProfile();
  } catch (error) {
    profileError = error.message;
  }

  if (!profile) {
    mount(
      root,
      h(
        'div',
        { class: 'auth-wrap' },
        h(
          'div',
          { class: 'panel narrow' },
          h('h1', {}, 'Account not linked'),
          h('p', { class: 'muted' }, `Signed in as ${who}, but no profile row is linked to this account yet.`),
          h('p', { class: 'muted' }, 'An administrator must add you to Users & Team with an outlet.'),
          profileError ? banner('error', profileError) : null,
          h('button', { class: 'btn secondary block', onclick: logout }, 'Sign out'),
        ),
      ),
    );
    return;
  }

  const visibleNav = NAV.filter((n) => !n.roles || n.roles.includes(profile.role));
  let pendingRequests = 0;

  const sidebar = h('aside', { class: 'sidebar', id: 'sidebar' });
  const content = h('main', { class: 'content' });
  const scrim = h('div', { class: 'scrim', hidden: true, onclick: () => closeDrawer() });

  const closeDrawer = () => {
    sidebar.classList.remove('open');
    scrim.hidden = true;
  };
  const openDrawer = () => {
    sidebar.classList.add('open');
    scrim.hidden = false;
  };

  // Which view is rendered right now, so hash navigation never re-renders the
  // page (or re-fetches) for the view that is already on screen.
  let currentView = null;

  // The red top bar (MyCash-style shell): current page name + today's date.
  const hourNow = new Date().getHours();
  const greetingWord = hourNow < 12 ? 'Good morning' : hourNow < 17 ? 'Good afternoon' : 'Good evening';
  const firstName = String(profile.full_name || profile.username || 'there').trim().split(/\s+/)[0];
  const topbarView = h('strong', { id: 'topbar-view' }, greetingWord + ', ' + firstName);

  const renderView = (view) => {
    currentView = view;
    for (const b of sidebar.querySelectorAll('button[data-view]')) {
      const on = b.dataset.view === view;
      b.classList.toggle('active', on);
      b.setAttribute('aria-current', on ? 'page' : 'false');
    }
    closeDrawer();
    const entry = visibleNav.find((n) => n.id === view) ?? visibleNav[0];
    document.title = `${entry.label} · SIM Registry`;
    mount(content, h('div', { class: 'panel' }, h('p', { class: 'muted' }, 'Loading…')));
    entry.render(content, { profile, go });
    refreshPendingRequests();
    window.scrollTo({ top: 0 });
  };

  // Badges: requests waiting for review, and scans waiting in Reconciliation.
  async function refreshPendingRequests() {
    if (profile.role !== 'admin' && profile.role !== 'team_leader') {
      if (profile.role === 'supervisor') await refreshReconciliationBadge();
      return;
    }
    const [stockPending, cardPending] = await Promise.all([
      fetchPendingRequestCount().catch(() => 0),
      fetchPendingCardRequests().catch(() => 0),
    ]);
    pendingRequests = stockPending + cardPending;
    const target = profile.role === 'team_leader' ? 'requests' : 'inventory';
    const button = sidebar.querySelector(`[data-view="${target}"]`);
    if (!button) return;
    const existing = button.querySelector('.nav-badge');
    if (pendingRequests) {
      if (existing) existing.textContent = String(pendingRequests);
      else button.append(h('span', { class: 'nav-badge' }, String(pendingRequests)));
    } else if (existing) {
      existing.remove();
    }
    await refreshReconciliationBadge();
  }

  async function refreshReconciliationBadge() {
    if (profile.role !== 'team_leader' && profile.role !== 'supervisor') return;
    const count = await fetchReconciliationCount().catch(() => 0);
    const button = sidebar.querySelector('[data-view="inventory"]');
    if (!button) return;
    const existing = button.querySelector('.nav-badge.recon');
    if (count) {
      if (existing) existing.textContent = String(count);
      else button.append(h('span', { class: 'nav-badge recon' }, String(count)));
    } else if (existing) {
      existing.remove();
    }
  }

  // Inventory dispatches this after Add to stock / Not our card / bulk resolve.
  window.addEventListener('sim-recon-changed', () => { refreshReconciliationBadge(); });

  const viewFromHash = () => (window.location.hash || '#dashboard').slice(1);
  const normalise = (view) => (visibleNav.some((n) => n.id === view) ? view : 'dashboard');

  // Navigation is URL-driven (#dashboard, #records, #users), so Back/Forward and
  // deep links work. renderView is idempotent, so any path may call it safely.
  const go = (view) => {
    const target = normalise(view);
    const hashMatches = window.location.hash === `#${target}`;
    if (target !== currentView) renderView(target);
    else closeDrawer();
    if (!hashMatches) {
      // The boot view is written with replaceState (see below) so it is a real
      // history entry that Back can return to; later navigation pushes.
      if (window.location.hash === '') window.history.replaceState(null, '', `#${target}`);
      else window.location.hash = `#${target}`;
    }
  };

  window.addEventListener('hashchange', () => {
    const v = normalise(viewFromHash());
    if (v !== currentView) renderView(v);
  });

  sidebar.append(
    h(
      'div',
      { class: 'brand' },
      h('img', { src: '/amtel-logo-mark.png', alt: 'Amtel' }),
      h('span', { class: 'brand-name' }, 'SIM Registry'),
    ),
    h(
      'nav',
      { 'aria-label': 'Primary' },
      h('div', { class: 'nav-title' }, 'Workspace'),
      ...visibleNav.filter((n) => !n.hidden).map((n) =>
        h(
          'button',
          { dataset: { view: n.id }, onclick: () => go(n.id), onmouseenter: () => prefetchView(n.id), onfocus: () => prefetchView(n.id) },
          icon(n.icon, 18),
          n.label,
          n.id === 'inventory' && profile.role === 'admin' && pendingRequests
            ? h('span', { class: 'nav-badge' }, String(pendingRequests))
            : null,
        ),
      ),
    ),
    h('div', { class: 'spacer' }),
    createInstallButton('btn secondary'),
    h('button', { class: 'btn secondary', onclick: logout }, icon('logout', 16, 'ico', true), 'Sign out'),
  );

  const todayLabel = new Date().toLocaleDateString('en-GB', {
    weekday: 'short', day: 'numeric', month: 'short', year: 'numeric',
  });
  // Dark-mode switch lives in the top header (moon = go dark, sun = go light).
  const themeBtn = h(
    'button',
    { class: 'icon-btn topbar-theme', type: 'button', title: 'Dark mode' },
    icon('moon', 18, 'ico', true),
  );
  const syncThemeButton = () => {
    const dark = currentTheme() === 'dark';
    themeBtn.replaceChildren(icon(dark ? 'sun' : 'moon', 18, 'ico', true));
    themeBtn.title = dark ? 'Light mode' : 'Dark mode';
    themeBtn.setAttribute('aria-label', dark ? 'Switch to light mode' : 'Switch to dark mode');
  };
  themeBtn.onclick = () => {
    applyTheme(currentTheme() === 'dark' ? 'light' : 'dark');
    syncThemeButton();
  };
  syncThemeButton();

  const topbar = h(
    'header',
    { class: 'topbar' },
    h('div', { class: 'topbar-title' }, topbarView, h('span', { class: 'topbar-date' }, todayLabel)),
    themeBtn,
    h(
      'div',
      { class: 'topbar-user' },
      h(
        'div',
        { class: 'who-text' },
        h('div', { class: 'name' }, 'Hi, ' + (profile.full_name || profile.username)),
        h('div', { class: 'meta' }, [profile.outlet_name, roleName(profile.role)].filter(Boolean).join(' · ')),
      ),
      avatar(profile.full_name, profile.username),
    ),
  );

  mount(
    root,
    h(
      'div',
      { class: 'shell' },
      sidebar,
      scrim,
      h(
        'div',
        { class: 'main-col' },
        topbar,
        h(
          'button',
          { class: 'btn secondary sm menu-btn', onclick: openDrawer, 'aria-label': 'Open menu' },
          icon('menu', 16, 'ico', true),
          'Menu',
        ),
        content,
      ),
    ),
  );
  // First paint: honour a deep link (#records), otherwise start at the
  // dashboard. The URL is normalised with replaceState so the landing view is
  // not an extra Back stop.
  // Need a second history entry so the very first Back stays inside the app.
  // A fresh page load (including sign-in) already owns one entry, so pushing
  // our own would make Back leave the app; a deep link (#users) adds an entry
  // of its own and must not get another one either.
  const bootView = normalise(viewFromHash());
  const bootHasOwnEntry = window.location.hash !== '' && window.location.hash !== `#${bootView}`;
  if (window.location.hash === '') {
    // Set the hash first: replacing on a hashless URL only rewrites the current
    // entry, while replacing an existing hash can pop it off the stack.
    window.location.hash = `#${bootView}`;
  }
  if (!bootHasOwnEntry) window.history.pushState(null, '', `#${bootView}`);
  go(bootView);
  refreshPendingRequests();

  // Note: creating a user no longer signs the new account in. Accounts are made
  // by the admin-user Edge Function with the service role, so the administrator
  // keeps their own session. (The Neon build used signUp, which did switch the
  // browser to the new user — that whole workaround is gone.)
}

async function logout() {
  // Kick off the session revocation, but NEVER block the UI on it: a slow or
  // failed request must not leave the user stuck signed in. If the sign-out
  // call really fails, the session is still live, so show the error and let
  // them reload instead of pretending they are signed out.
  const pending = signOut().then(
    () => ({ ok: true }),
    (error) => ({ ok: false, error }),
  );
  window.location.hash = '#dashboard';
  mount(root, h('div', { class: 'auth-wrap' }, h('div', { class: 'panel narrow' }, h('p', { class: 'muted' }, 'Signing out…'))));

  const outcome = await Promise.race([
    pending,
    new Promise((resolve) => setTimeout(() => resolve({ ok: true, timedOut: true }), 8000)),
  ]);

  if (!outcome.ok) {
    mount(
      root,
      h(
        'div',
        { class: 'auth-wrap' },
        h(
          'div',
          { class: 'panel narrow' },
          banner('error', `Could not sign out: ${outcome.error?.message ?? 'unknown error'}`),
          h('button', { class: 'btn block', onclick: () => window.location.reload() }, 'Reload'),
        ),
      ),
    );
    return;
  }
  await boot();
}

document.documentElement.dataset.supabaseUrl = SUPABASE_URL;

initPwa();

start().catch((error) => {
  mount(root, h('div', { class: 'panel narrow' }, h('h1', {}, 'Could not start'), h('p', { class: 'error' }, error.message)));
});

export { LOADING };


