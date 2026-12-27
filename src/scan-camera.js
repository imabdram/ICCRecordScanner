/**
 * Sales-rep ICCID scanner for the website.
 *
 * Opens the phone's FRONT camera (facingMode: user), decodes barcodes with ZXing
 * (Code 128 / Code 39 / Code 93 / ITF / QR / DataMatrix / PDF417 — the formats
 * printed on SIM packs), validates the ICCID with the same Luhn rule as the
 * Android app, then applies the app's ownership rules via the card_owner RPC.
 *
 * Returns the ICCID when the scan may continue (so the caller can open the
 * customer form), or null when cancelled.
 */
import { h, icon } from './ui.js';
import { supabase } from './supabase.js';
import { isIccid } from './iccid.js';

export async function openIccidScanner() {
  return new Promise((resolve) => {
    let reader = null;
    let controls = null;
    let closed = false;
    let busy = false;
    let facing = 'user';
    let cameraList = [];
    let cameraIndex = -1;
    let lastInvalidAt = 0;
    let detectTimer = null;
    let currentIccid = '';
    let cameraFailed = false;
    let permissionStatus = null;
    let currentTrack = null;
    let torchOn = false;
    let manualTorch = false;
    let autoTorchDone = false;
    let zoomCap = null;
    let zoomValue = null;
    let brightnessTimer = null;

    const video = document.createElement('video');
    video.className = 'scan-video';
    video.muted = true;
    video.playsInline = true;
    video.setAttribute('playsinline', '');

    const statusSlot = h('p', { class: 'scan-status' }, 'Starting the front camera…');
    const helpSlot = h('div', { class: 'scan-help' });
    const hint = h('p', { class: 'scan-hint' }, 'Front camera · hold the ICCID barcode inside the frame');
    const switchBtn = h(
      'button',
      { class: 'btn secondary', type: 'button' },
      'Switch camera',
    );
    const torchBtn = h(
      'button',
      { class: 'btn secondary', type: 'button', hidden: true, title: 'Light for dark places' },
      'Torch off',
    );
    const zoomOut = h(
      'button',
      { class: 'btn secondary', type: 'button', hidden: true, title: 'Zoom out' },
      '−',
    );
    const zoomIn = h(
      'button',
      { class: 'btn secondary', type: 'button', hidden: true, title: 'Zoom in' },
      '+',
    );
    const closeBtn = h(
      'button',
      { class: 'icon-btn scan-close', type: 'button', 'aria-label': 'Close scanner', title: 'Close' },
      icon('close', 18, 'ico', true),
    );

    const overlay = h(
      'div',
      { class: 'scan-overlay' },
      h(
        'div',
        { class: 'scan-shell', role: 'dialog', 'aria-modal': 'true', 'aria-label': 'Scan an ICCID' },
        h(
          'div',
          { class: 'scan-top' },
          h('div', {}, h('strong', {}, 'Scan ICCID'), h('span', {}, 'Point the camera at the barcode on the SIM pack')),
          closeBtn,
        ),
        h('div', { class: 'scan-stage' }, video, h('div', { class: 'scan-frame' }), hint, statusSlot),
        helpSlot,
        h(
          'div',
          { class: 'scan-actions' },
          h('span', { class: 'scan-tip' }, 'The ICCID is copied automatically when read.'),
          torchBtn,
          zoomOut,
          zoomIn,
          switchBtn,
          h(
            'button',
            { class: 'btn ghost', type: 'button', onclick: () => finish(null) },
            'Cancel',
          ),
        ),
      ),
    );

    function setStatus(text, tone = '') {
      statusSlot.textContent = text;
      statusSlot.className = 'scan-status' + (tone ? ' ' + tone : '');
    }

    function stopStream() {
      if (detectTimer) { clearInterval(detectTimer); detectTimer = null; }
      if (brightnessTimer) { clearInterval(brightnessTimer); brightnessTimer = null; }
      try { controls?.stop(); } catch (_) {}
      controls = null;
      try {
        const stream = video.srcObject;
        if (stream) stream.getTracks().forEach((t) => t.stop());
      } catch (_) {}
      video.srcObject = null;
      currentTrack = null;
      torchOn = false;
      manualTorch = false;
      autoTorchDone = false;
      zoomCap = null;
      zoomValue = null;
      torchBtn.hidden = true;
      torchBtn.textContent = 'Torch off';
      zoomIn.hidden = true;
      zoomOut.hidden = true;
    }

    // ---- camera helpers: torch (low light) + zoom (wide angle) -------------
    function updateZoomButtons() {
      if (!zoomCap) return;
      const span = zoomCap.max - zoomCap.min;
      const atMin = (zoomValue ?? zoomCap.min) <= zoomCap.min + span * 0.001;
      const atMax = (zoomValue ?? zoomCap.min) >= zoomCap.max - span * 0.001;
      zoomOut.disabled = torchOn || atMin;
      zoomIn.disabled = torchOn || atMax;
    }

    async function setTorch(on, manual = true) {
      if (!currentTrack) return;
      // Android Chrome cannot combine the torch with a zoom constraint: reset
      // zoom to its minimum before switching the light on.
      if (on && zoomCap) {
        try {
          await currentTrack.applyConstraints({ advanced: [{ zoom: zoomCap.min }] });
          zoomValue = zoomCap.min;
          updateZoomButtons();
        } catch (_) { /* the zoom reset is best effort */ }
        await new Promise((resolve) => setTimeout(resolve, 80));
      }
      let ok = false;
      try {
        // Torch only works inside the advanced array, never as a basic constraint.
        await currentTrack.applyConstraints({ advanced: [{ torch: on }] });
        const now = currentTrack.getSettings ? currentTrack.getSettings() : {};
        if (typeof now.torch === 'boolean' && now.torch !== on) {
          await new Promise((resolve) => setTimeout(resolve, 140));
          const again = currentTrack.getSettings ? currentTrack.getSettings() : {};
          ok = !(typeof again.torch === 'boolean' && again.torch !== on);
        } else {
          ok = true;
        }
      } catch (_) {
        ok = false;
      }
      if (ok) {
        torchOn = on;
        if (manual) manualTorch = true;
        torchBtn.textContent = on ? 'Torch on' : 'Torch off';
        updateZoomButtons();
        setStatus(on ? 'Torch on — hold the barcode inside the frame' : 'Torch off — hold the barcode inside the frame');
      } else {
        torchOn = false;
        torchBtn.textContent = 'Torch off';
        torchBtn.hidden = false;
        updateZoomButtons();
        setStatus('Torch could not be switched on. Switch to the back camera, or add more light.', 'error');
      }
    }

    async function zoomBy(direction) {
      if (!currentTrack || !zoomCap) return;
      if (torchOn) await setTorch(false, true); // torch and zoom are exclusive on Android Chrome
      const span = zoomCap.max - zoomCap.min;
      const step = span / 8;
      const value = Math.min(zoomCap.max, Math.max(zoomCap.min, (zoomValue ?? zoomCap.min) + direction * step));
      zoomValue = value;
      try {
        await currentTrack.applyConstraints({ advanced: [{ zoom: value }] });
        updateZoomButtons();
      } catch (_) {
        zoomIn.hidden = true;
        zoomOut.hidden = true;
      }
    }
    function startBrightnessProbe() {
      if (brightnessTimer) clearInterval(brightnessTimer);
      const canvas = document.createElement('canvas');
      canvas.width = 40;
      canvas.height = 30;
      const ctx = canvas.getContext('2d', { willReadFrequently: true });
      brightnessTimer = window.setInterval(() => {
        if (closed || busy || !currentTrack || torchBtn.hidden || torchOn || manualTorch || autoTorchDone) return;
        if (!video.videoWidth) return;
        try {
          ctx.drawImage(video, 0, 0, 40, 30);
          const data = ctx.getImageData(0, 0, 40, 30).data;
          let total = 0;
          for (let i = 0; i < data.length; i += 4) {
            total += 0.2126 * data[i] + 0.7152 * data[i + 1] + 0.0722 * data[i + 2];
          }
          const avg = total / (40 * 30);
          if (avg < 48) {
            autoTorchDone = true; // switch the light on once in a dark room
            setTorch(true, false);
          }
        } catch (_) { /* frame not ready */ }
      }, 1200);
    }

    function cleanup() {
      closed = true;
      stopStream();
      document.removeEventListener('keydown', onKey);
      overlay.remove();
    }

    function finish(iccid) {
      if (closed) return;
      cleanup();
      resolve(iccid);
    }

    function onKey(event) {
      if (event.key === 'Escape' && !closed) finish(null);
    }

    function cameraErrorMessage(error) {
      const name = String(error?.name ?? '');
      if (name === 'NotAllowedError' || name === 'SecurityError') {
        return 'Camera permission was blocked. Allow camera access for this site in the browser, then try again.';
      }
      if (name === 'NotFoundError' || name === 'OverconstrainedError' || name === 'DevicesNotFoundError') {
        return 'No camera was found on this device.';
      }
      if (name === 'NotReadableError' || name === 'TrackStartError') {
        return 'The camera is busy in another app. Close it and try again.';
      }
      return 'The camera could not start. Use Add record to type the ICCID instead.';
    }

    function showCameraError(error) {
      const name = String(error?.name ?? '');
      const insecure = !window.isSecureContext;
      const unsupported = !navigator.mediaDevices || !navigator.mediaDevices.getUserMedia;
      let title = 'The camera could not start';
      let steps = ["Use 'Add record' to type the ICCID instead."];
      if (insecure) {
        title = 'Camera needs a secure page';
        steps = ['Open this site through https:// (the Vercel address), not a local http address.'];
      } else if (unsupported) {
        title = 'This browser cannot open the camera';
        steps = ['Open the website in Chrome or Edge on the phone, or use Add record to type the ICCID.'];
      } else if (name === 'NotAllowedError' || name === 'SecurityError') {
        title = 'Camera is blocked for this site';
        steps = [
          'Tap the lock / site settings icon at the left of the address bar and set Camera to Allow — the scanner starts again by itself.',
          'If it still does not start, reload the page and tap Scan card again.',
          'On Android you may also need: Settings → Apps → Chrome → Permissions → Camera → Allow.',
          'Opened this link inside WhatsApp or another app? Choose “Open in Chrome” instead.',
        ];
      } else if (name === 'NotFoundError' || name === 'OverconstrainedError' || name === 'DevicesNotFoundError') {
        title = 'No camera was found on this device';
        steps = ['Connect a camera (desktop) or use Add record to type the ICCID.'];
      } else if (name === 'NotReadableError' || name === 'TrackStartError') {
        title = 'The camera is busy in another app';
        steps = ['Close the other camera app or tab, then tap Try again.'];
      }
      const buttons = [];
      if (!insecure && !unsupported) {
        buttons.push(h('button', { class: 'btn', type: 'button', onclick: () => { helpSlot.replaceChildren(); startCamera(); } }, 'Try again'));
      }
      buttons.push(h('button', { class: 'btn secondary', type: 'button', onclick: () => window.location.reload() }, 'Reload page'));
      helpSlot.replaceChildren(
        h(
          'div',
          { class: 'scan-help-box' },
          h('strong', {}, title),
          ...steps.map((text) => h('p', {}, text)),
          h('div', { class: 'scan-help-actions' }, ...buttons),
        ),
      );
    }
    // Chrome lets the user flip Camera from the address-bar popup while this
    // scanner is already open. When permission becomes granted, start again
    // automatically instead of leaving the old "blocked" message on screen.
    function watchCameraPermission() {
      const perms = navigator.permissions;
      if (!perms || !perms.query) return;
      const attach = (status) => {
        permissionStatus = status;
        status.onchange = () => {
          if (status.state === 'granted' && cameraFailed && !busy && !closed) {
            cameraFailed = false;
            helpSlot.replaceChildren();
            setStatus('Camera allowed — starting…');
            startCamera();
          }
        };
      };
      if (permissionStatus) {
        attach(permissionStatus);
      } else {
        perms.query({ name: 'camera' }).then(attach).catch(() => {});
      }
    }

    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState === 'visible' && cameraFailed && !busy && !closed) {
        helpSlot.replaceChildren();
        startCamera();
      }
    });
    function cameraDisplayName() {
      const cam = cameraIndex >= 0 ? cameraList[cameraIndex] : null;
      if (cam) return cam.label || ('Camera ' + (cameraIndex + 1));
      return facing === 'user' ? 'Front camera' : 'Back camera';
    }

    function updateCameraUi() {
      const n = cameraList.length;
      if (n > 1) {
        switchBtn.disabled = false;
        switchBtn.textContent = 'Switch camera (' + (Math.max(0, cameraIndex) + 1) + '/' + n + ')';
        switchBtn.title = 'Switch through every camera on this device';
      } else if (n === 1) {
        switchBtn.disabled = true;
        switchBtn.textContent = '1 camera';
        switchBtn.title = cameraDisplayName();
      } else {
        switchBtn.disabled = false;
        switchBtn.textContent = 'Switch camera';
        switchBtn.title = 'Switch camera';
      }
    }
    async function startCamera() {
      if (closed) return;
      helpSlot.replaceChildren();
      setStatus('Starting ' + cameraDisplayName() + '…');
      hint.textContent = cameraDisplayName() + ' · hold the ICCID barcode inside the frame';
      updateCameraUi();
      stopStream();

      const md = navigator.mediaDevices;
      if (!md || !md.getUserMedia) {
        const err = { name: window.isSecureContext ? 'NotSupportedError' : 'InsecureContextError' };
        cameraFailed = true;
        setStatus(cameraErrorMessage(err), 'error');
        showCameraError(err);
        return;
      }

      // 1) Open the camera FIRST, inside the click that opened the scanner.
      //    Android Chrome is much happier when getUserMedia is called from the
      //    user's tap, before any lazy import/network wait. Try the requested
      //    camera, a relaxed constraint, then any camera.
      const wants = facing === 'user' ? 'user' : 'environment';
      const attempts = [];
      // When Switch camera has chosen a specific physical camera, open exactly that one.
      const picked = cameraIndex >= 0 ? cameraList[cameraIndex] : null;
      if (picked && picked.deviceId) {
        attempts.push(
          { audio: false, video: { deviceId: { exact: picked.deviceId }, width: { ideal: 1920 }, height: { ideal: 1080 } } },
          { audio: false, video: { deviceId: { exact: picked.deviceId }, width: { ideal: 1280 }, height: { ideal: 720 } } },
          { audio: false, video: { deviceId: { exact: picked.deviceId } } },
        );
      }
      attempts.push(
        { audio: false, video: { facingMode: { ideal: wants }, width: { ideal: 1920 }, height: { ideal: 1080 } } },
        { audio: false, video: { facingMode: { ideal: wants }, width: { ideal: 1280 }, height: { ideal: 720 } } },
        { audio: false, video: { facingMode: wants } },
        { audio: false, video: { facingMode: { ideal: wants } } },
        { audio: false, video: true },
      );
      let stream = null;
      let lastErr = null;
      for (const constraints of attempts) {
        try {
          stream = await md.getUserMedia(constraints);
          break;
        } catch (err) {
          lastErr = err;
          if (err && (err.name === 'NotAllowedError' || err.name === 'SecurityError')) break;
        }
      }
      if (!stream) {
        if (closed) return;
        cameraFailed = true;
        setStatus(cameraErrorMessage(lastErr), 'error');
        showCameraError(lastErr);
        watchCameraPermission();
        return;
      }
      if (closed) {
        stream.getTracks().forEach((track) => track.stop());
        return;
      }

      video.srcObject = stream;
      try { await video.play(); } catch (_) { /* ZXing plays it again below */ }

      // Torch for low light, zoom for wide-angle cameras, continuous focus.
      const track = stream.getVideoTracks()[0];
      currentTrack = track;
      // Enumerate every video input now that permission is granted, so Switch
      // camera can cycle through all of them (front, back, wide, USB, ...).
      try {
        const all = (await md.enumerateDevices()).filter((d) => d.kind === 'videoinput');
        if (all.length) {
          cameraList = all;
          const settings = (track.getSettings && track.getSettings()) || {};
          const actual = settings.deviceId || '';
          const found = cameraList.findIndex((c) => c.deviceId === actual);
          if (found >= 0) cameraIndex = found;
          else if (cameraIndex < 0 || cameraIndex >= cameraList.length) cameraIndex = 0;
          hint.textContent = cameraDisplayName() + ' · hold the ICCID barcode inside the frame';
          updateCameraUi();
        }
      } catch (_) { /* device list unavailable: keep normal facing controls */ }
      let caps = {};
      try { caps = (track.getCapabilities && track.getCapabilities()) || {}; } catch (_) {}
      const torchSupported = caps.torch === true || (Array.isArray(caps.torch) && caps.torch.includes(true));
      if (torchSupported) {
        torchBtn.hidden = false;
        torchBtn.disabled = false;
        torchBtn.textContent = 'Torch off';
      }
      try {
        const focus = caps.focusMode;
        if (!focus || (Array.isArray(focus) && focus.includes('continuous'))) {
          await track.applyConstraints({ advanced: [{ focusMode: 'continuous' }] });
        }
      } catch (_) { /* focus mode is optional */ }
      if (caps.zoom && typeof caps.zoom.max === 'number' && caps.zoom.max > caps.zoom.min) {
        zoomCap = caps.zoom;
        // Start at minimum zoom: on Android Chrome torch and zoom cannot be
        // active together, so wide-angle users use + when they need it, and
        // the Torch button resets zoom to minimum before switching the light on.
        zoomValue = zoomCap.min;
        zoomIn.hidden = false;
        zoomOut.hidden = false;
        updateZoomButtons();
      }
      startBrightnessProbe();

      const onCodeText = (rawText) => {
        if (closed || busy) return;
        const digits = String(rawText ?? '').replace(/\D/g, '');
        if (digits.length < 6) return;
        if (isIccid(digits)) {
          handleCode(digits);
        } else {
          const now = Date.now();
          if (now - lastInvalidAt > 1600) {
            lastInvalidAt = now;
            setStatus('That barcode is not a valid ICCID — keep the barcode steady and try again.', 'error');
          }
        }
      };

      try {
        let usedNative = false;
        // 2a) Android Chrome has the native BarcodeDetector: fast, hardware backed.
        if (typeof window.BarcodeDetector === 'function') {
          try {
            const supported = (await window.BarcodeDetector.getSupportedFormats()) || [];
            const wanted = ['code_128', 'code_39', 'code_93', 'itf', 'qr_code', 'data_matrix', 'pdf417']
              .filter((name) => supported.includes(name));
            if (wanted.length) {
              const detector = new window.BarcodeDetector({ formats: wanted });
              let ticking = false;
              detectTimer = window.setInterval(async () => {
                if (closed || busy || ticking || video.readyState < 2) return;
                ticking = true;
                try {
                  const found = await detector.detect(video);
                  for (const item of found || []) {
                    onCodeText(item.rawValue ?? '');
                    if (busy || closed) break;
                  }
                } catch (_) {
                  /* a single failed frame is normal while the camera focuses */
                } finally {
                  ticking = false;
                }
              }, 70);
              usedNative = true;
            }
          } catch (_) {
            usedNative = false;
          }
        }
        if (closed) { stopStream(); return; }

        // 2b) Other browsers: ZXing reading the already-open stream.
        if (!usedNative) {
          const [{ BrowserMultiFormatReader }, zx] = await Promise.all([
            import('@zxing/browser'),
            import('@zxing/library'),
          ]);
          if (!reader) {
            const { DecodeHintType, BarcodeFormat } = zx;
            const hints = new Map([[DecodeHintType.TRY_HARDER, true]]);
            reader = new BrowserMultiFormatReader(hints, {
              delayBetweenScanAttempts: 50,
              delayBetweenScanSuccess: 200,
              tryPlayVideoTimeout: 6000,
            });
            reader.possibleFormats = [
              BarcodeFormat.CODE_128,
              BarcodeFormat.CODE_39,
              BarcodeFormat.CODE_93,
              BarcodeFormat.ITF,
              BarcodeFormat.QR_CODE,
              BarcodeFormat.DATA_MATRIX,
              BarcodeFormat.PDF_417,
            ];
          }
          if (closed) { stopStream(); return; }
          controls = await reader.decodeFromStream(stream, video, (result) => {
            if (result) onCodeText(result.getText());
          });
        }
        if (closed) { stopStream(); return; }
        cameraFailed = false;
        setStatus('Scanning… hold the barcode inside the frame');
      } catch (error) {
        stopStream();
        if (closed) return;
        cameraFailed = true;
        setStatus(cameraErrorMessage(error), 'error');
        showCameraError(error);
        watchCameraPermission();
      }
    }
    /** Warning dialog inside the scanner. Returns Promise<boolean> (continue?). */
    function askWarning({ title, lines, okLabel = 'Continue', cancelLabel = 'Stop and scan another' }) {
      return new Promise((answer) => {
        const okBtn = h('button', { class: 'btn', type: 'button' }, okLabel);
        const cancelBtn = cancelLabel
          ? h('button', { class: 'btn secondary', type: 'button' }, cancelLabel)
          : null;
        const box = h(
          'div',
          { class: 'scan-dialog-back' },
          h(
            'div',
            { class: 'scan-dialog', role: 'alertdialog', 'aria-modal': 'true' },
            h('h2', {}, title),
            h('p', { class: 'scan-dialog-iccid mono' }, currentIccid),
            ...lines.map((text) => h('p', { class: 'scan-dialog-text' }, text)),
            h(
              'div',
              { class: 'scan-dialog-actions' },
              cancelBtn,
              okBtn,
            ),
          ),
        );
        okBtn.onclick = () => { okBtn.disabled = true; box.remove(); answer(!cancelBtn); };
        if (cancelBtn) cancelBtn.onclick = () => { box.remove(); answer(false); };
        overlay.append(box);
      });
    }

    async function handleCode(iccid) {
      if (busy || closed) return;
      busy = true;
      currentIccid = iccid;
      stopStream();
      if (navigator.vibrate) { try { navigator.vibrate(60); } catch (_) {} }
      try { await navigator.clipboard.writeText(iccid); } catch (_) {}
      setStatus('ICCID ' + iccid + ' · copied · checking the card…');

      let owner = null;
      try {
        const { data, error } = await supabase().rpc('card_owner', { p_iccid: iccid });
        if (error) throw error;
        owner = data;
      } catch (error) {
        if (closed) return;
        setStatus('Could not check this card: ' + (error?.message || 'network error') + '. Try again.', 'error');
        busy = false;
        await startCamera();
        return;
      }
      if (closed) return;

      const found = owner?.found === true;
      const status = owner?.status ?? '';
      const assigned = String(owner?.assigned_to ?? '').trim();
      let goOn = false;

      if (!found) {
        goOn = await askWarning({
          title: 'This card is not in stock',
          lines: [
            'It is not in the outlet stock at all.',
            'If you continue, the scan is recorded and your counter manager is asked to add the card to stock.',
          ],
        });
      } else if (owner?.yours === true) {
        if (status === 'issued' || status === 'in_stock') {
          goOn = true;
        } else if (status === 'registered') {
          await askWarning({
            title: 'Already registered',
            lines: ['This card is already registered to a customer.'],
            okLabel: 'Scan another',
            cancelLabel: null,
          });
        } else {
          await askWarning({
            title: 'This card cannot be scanned',
            lines: ['Its status is ' + status + '.'],
            okLabel: 'Scan another',
            cancelLabel: null,
          });
        }
      } else if (status === 'issued' || status === 'in_stock') {
        if (assigned) {
          goOn = await askWarning({
            title: 'This card is not yours',
            lines: [
              'It is assigned to ' + assigned + '.',
              'If you continue, the scan is recorded but the card stays with ' + assigned + '.',
            ],
          });
        } else {
          // v100: scanning an unassigned outlet-stock card claims it for this rep.
          // No confirmation needed — go straight to the Add record window.
          goOn = true;
        }
      } else if (status === 'registered') {
        await askWarning({
          title: 'Already registered',
          lines: [assigned ? 'It is registered by ' + assigned + '.' : 'This card is already registered.'],
          okLabel: 'Scan another',
          cancelLabel: null,
        });
      } else {
        await askWarning({
          title: 'This card cannot be scanned',
          lines: ['Its status is ' + status + '.'],
          okLabel: 'Scan another',
          cancelLabel: null,
        });
      }

      if (closed) return;
      if (goOn) {
        setStatus('Opening Add record…');
        finish(iccid);
        return;
      }
      busy = false;
      await startCamera();
    }

    torchBtn.onclick = () => setTorch(!torchOn);
    zoomIn.onclick = () => zoomBy(1);
    zoomOut.onclick = () => zoomBy(-1);
    switchBtn.onclick = async () => {
      if (busy || closed) return;
      if (cameraList.length > 1) {
        cameraIndex = (Math.max(0, cameraIndex) + 1) % cameraList.length;
      } else {
        facing = facing === 'user' ? 'environment' : 'user';
      }
      stopStream();
      await startCamera();
    };
    closeBtn.onclick = () => finish(null);
    overlay.addEventListener('click', (event) => { if (event.target === overlay) finish(null); });

    document.addEventListener('keydown', onKey);
    document.body.append(overlay);
    startCamera();
  });
}
