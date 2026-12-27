/**
 * Install-as-web-app support for Android Chrome and iOS Safari.
 *
 * - registers the service worker + manifest (browser sees an installable PWA)
 * - captures Chrome's `beforeinstallprompt` and replays it from the Install button
 * - on iOS Safari (no install prompt exists) the button opens Add to Home Screen
 *   instructions with the Share icon name and the exact menu steps
 */
import { h, icon } from './ui.js';

let deferredPrompt = null;
let started = false;

export function isStandalone() {
  try {
    return window.matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;
  } catch (_) {
    return false;
  }
}

export function isIosDevice() {
  const ua = navigator.userAgent || '';
  if (/iphone|ipad|ipod/i.test(ua)) return true;
  // iPadOS 13+ reports itself as a Mac with touch.
  return navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1;
}

export function installLabel() {
  if (isStandalone()) return 'App installed';
  if (isIosDevice()) return 'Add to Home Screen';
  return 'Install app';
}

function refreshInstallButtons() {
  const installed = isStandalone();
  document.querySelectorAll('[data-install-app]').forEach((button) => {
    button.hidden = installed;
    button.title = installed ? 'Already installed' : installLabel();
    const label = button.querySelector('.install-label');
    if (label) label.textContent = installLabel();
  });
}

function step(number, text) {
  return h(
    'li',
    { class: 'install-step' },
    h('span', { class: 'install-step-num' }, String(number)),
    h('span', {}, text),
  );
}

/** The manual instructions shown when there is no native install prompt. */
export function showInstallHelp() {
  document.querySelector('.install-help-overlay')?.remove();
  const ios = isIosDevice();
  const android = /android/i.test(navigator.userAgent || '');
  const title = ios ? 'Add SIM Registry to your Home Screen' : 'Install SIM Registry';
  const intro = ios
    ? 'Safari cannot pop up an install dialog — use the Share menu. Takes about 10 seconds.'
    : android
      ? 'Chrome can add SIM Registry like a normal app. If the native popup did not appear, use the browser menu.'
      : 'Install SIM Registry as a desktop app, or use your phone browser to add it to the Home Screen.';

  const steps = [];
  if (ios) {
    steps.push('Open this page in Safari (if the link is inside WhatsApp or another app, tap “Open in Safari”).');
    steps.push('Tap the Share button — the square with an arrow pointing up — in Safari’s toolbar.');
    steps.push('Scroll the menu and tap “Add to Home Screen”, then tap “Add” in the top-right corner.');
    steps.push('SIM Registry appears on your Home Screen like an app. Sign in with your normal username and password.');
  } else if (android) {
    steps.push('Open this page in Chrome (not inside WhatsApp or another in-app browser).');
    steps.push('Tap the three-dot menu ⋮ at the top right.');
    steps.push('Tap “Install app” (or “Add to Home screen”), then confirm “Install”.');
    steps.push('SIM Registry appears on your Home Screen and opens full-screen without the address bar.');
  } else {
    steps.push('Chrome / Edge on a computer: click the install icon at the right end of the address bar, or the three-dot menu → “Install SIM Registry”.');
    steps.push('On a phone: open this page in Chrome or Safari and use “Install app” / “Add to Home Screen”.');
  }

  const overlay = h('div', { class: 'modal-overlay install-help-overlay' });
  const close = () => {
    overlay.remove();
    document.removeEventListener('keydown', onKey);
  };
  const onKey = (event) => {
    if (event.key === 'Escape') close();
  };
  overlay.onclick = (event) => {
    if (event.target === overlay) close();
  };
  overlay.append(
    h(
      'div',
      { class: 'modal install-help', role: 'dialog', 'aria-modal': 'true', 'aria-labelledby': 'install-help-title' },
      h(
        'div',
        { class: 'modal-head' },
        h(
          'div',
          {},
          h('h2', { id: 'install-help-title' }, title),
          h('p', { class: 'sub install-intro' }, intro),
        ),
        h(
          'button',
          { class: 'icon-btn', type: 'button', 'aria-label': 'Close install instructions', onclick: close },
          icon('close', 16, 'ico', true),
        ),
      ),
      h('ol', { class: 'install-steps' }, ...steps.map((text, i) => step(i + 1, text))),
      h(
        'p',
        { class: 'install-note' },
        'Bring your existing account — installing only puts a shortcut on your device, it does not change your data.',
      ),
      h(
        'div',
        { class: 'modal-actions' },
        h('button', { class: 'btn', type: 'button', onclick: close }, 'Got it'),
      ),
    ),
  );
  document.addEventListener('keydown', onKey);
  document.body.append(overlay);
}

/**
 * Called by the Install buttons. Uses Chrome's native install prompt when the
 * browser offered one; otherwise explains the manual Home Screen steps.
 */
export async function openInstallPrompt() {
  if (isStandalone()) return;
  if (deferredPrompt) {
    const promptEvent = deferredPrompt;
    deferredPrompt = null;
    try {
      promptEvent.prompt();
      await promptEvent.userChoice;
    } catch (_) {
      /* prompt can only be used once; fall back to instructions */
    }
    refreshInstallButtons();
    return;
  }
  showInstallHelp();
}

/** Returns the shared Install button. `className` lets each placement match. */
export function createInstallButton(className = 'btn secondary') {
  return h(
    'button',
    {
      class: className + ' install-btn',
      type: 'button',
      'data-install-app': '',
      hidden: isStandalone(),
      title: installLabel(),
      onclick: () => openInstallPrompt(),
    },
    icon('download', 16, 'ico', true),
    h('span', { class: 'install-label' }, installLabel()),
  );
}

export function initPwa() {
  if (started) return;
  started = true;

  window.addEventListener('beforeinstallprompt', (event) => {
    event.preventDefault();
    deferredPrompt = event;
    refreshInstallButtons();
  });
  window.addEventListener('appinstalled', () => {
    deferredPrompt = null;
    refreshInstallButtons();
  });
  try {
    window.matchMedia('(display-mode: standalone)').addEventListener?.('change', refreshInstallButtons);
  } catch (_) {}
  refreshInstallButtons();

  if ('serviceWorker' in navigator) {
    const register = () => {
      navigator.serviceWorker.register('/sw.js').catch(() => {
        /* Registration failure does not break the app; the Install button still
           offers the browser-menu instructions. */
      });
    };
    if (document.readyState === 'complete') register();
    else window.addEventListener('load', register, { once: true });
  }
}
