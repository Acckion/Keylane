const lifetime = 60_000;

function httpsOrigin(value) {
  try {
    const url = new URL(value);
    if (url.protocol === "https:" && !url.username && !url.password && url.origin.length <= 512) return url.origin;
  } catch {}
  return null;
}

// Runs in the extension's isolated world, main frame only. The fingerprint
// never crosses the native channel. No page-controlled code is evaluated.
function inspectDocument(includeText) {
  const href = location.href;
  const fingerprint = String(performance.timeOrigin) + "\n" + href;
  if (!includeText) return { fingerprint, href };
  const prefix = (document.body?.innerText ?? "").slice(0, 3072);
  const encoder = new TextEncoder();
  let text = "", size = 0;
  for (const character of prefix) {
    size += encoder.encode(character).length;
    if (size > 3072) break;
    text += character;
  }
  return { fingerprint, href, text };
}

export function createSafariGrant(api, now = () => performance.now(), randomID = () => crypto.randomUUID()) {
  let grant = null;
  let attempt = null;
  function revoke() { grant = null; attempt = null; }
  function live(value) { return grant === value && now() < value.deadline; }
  async function sample(tabId, text) {
    const replies = await api.scripting.executeScript({
      target: { tabId, frameIds: [0] }, func: inspectDocument, args: [text],
    });
    return replies.length === 1 && replies[0].frameId === 0 ? replies[0].result : null;
  }
  function sameTab(tab, candidate) {
    return tab?.active === true && !tab.incognito && tab.id === candidate.tabId &&
      tab.windowId === candidate.windowId && tab.url === candidate.url;
  }
  function selected() { return grant ?? attempt; }
  api.tabs.onActivated?.addListener(({tabId, windowId}) => {
    const value = selected();
    if (value && windowId === value.windowId && tabId !== value.tabId) revoke();
  });
  api.tabs.onUpdated?.addListener((tabId, change) => {
    if (selected()?.tabId === tabId && (change.status === "loading" || change.url !== undefined)) revoke();
  });
  api.tabs.onRemoved?.addListener(tabId => { if (selected()?.tabId === tabId) revoke(); });
  api.windows?.onFocusChanged?.addListener(windowId => {
    const value = selected();
    // Safari losing system focus to Keylane is expected. Focusing another
    // Safari window retires the original browser consent.
    if (value?.windowId !== undefined && windowId >= 0 && windowId !== value.windowId) revoke();
  });
  return {
    revoke,
    async approve() {
      revoke();
      const id = randomID();
      const pending = { id };
      attempt = pending;
      const started = now();
      const tabs = await api.tabs.query({ active: true, lastFocusedWindow: true });
      if (attempt !== pending || tabs.length !== 1) return null;
      const tab = tabs[0], origin = httpsOrigin(tab.url);
      if (!origin || tab.incognito || !Number.isInteger(tab.id) || !Number.isInteger(tab.windowId)) return null;
      const candidate = Object.assign(pending, { origin, url: tab.url, tabId: tab.id, windowId: tab.windowId, deadline: started + lifetime });
      const first = await sample(candidate.tabId, false);
      const current = await api.tabs.get(candidate.tabId);
      if (attempt !== candidate || !sameTab(current, candidate) || first?.href !== candidate.url ||
          !first.fingerprint || now() >= candidate.deadline) return null;
      grant = { ...candidate, fingerprint: first.fingerprint };
      return { id, origin };
    },
    async read(id, includeText) {
      const value = grant;
      if (!value || value.id !== id || typeof includeText !== "boolean" || !live(value)) return null;
      const tab = await api.tabs.get(value.tabId);
      if (!live(value) || !sameTab(tab, value)) return null;
      const result = await sample(value.tabId, includeText);
      if (!live(value) || result?.fingerprint !== value.fingerprint) return null;
      const after = await api.tabs.get(value.tabId);
      if (!live(value) || !sameTab(after, value)) return null;
      if (includeText && (typeof result.text !== "string" || new TextEncoder().encode(result.text).length > 3072)) return null;
      return { id, origin: value.origin, ...(includeText ? { text: result.text } : {}) };
    },
  };
}

export function connect(api) {
  const state = createSafariGrant(api);
  let port;
  let epoch = 0;
  // This listener is internal only. The manifest has no webpage messaging,
  // site-wide host permissions, content scripts or tab enumeration permission.
  api.runtime.onMessage.addListener(async (message, sender) => {
    if (sender.url !== api.runtime.getURL("popup.html")) return undefined;
    if (message?.kind !== "approve" && message?.kind !== "revoke") return { ok: false };
    const visit = ++epoch;
    if (message?.kind === "revoke") {
      state.revoke();
      port?.disconnect();
      port = undefined;
      return { ok: true };
    }
    port?.disconnect();
    port = undefined;
    try {
      const approval = await state.approve();
      if (!approval || visit !== epoch) return { ok: false };
      const candidate = api.runtime.connectNative("org.keylane.launcher");
      port = candidate;
      return await new Promise(resolve => {
        let ready = false;
        let reading = false;
        let lastSequence = 0;
        const expiry = setTimeout(() => {
          if (port === candidate) candidate.disconnect();
        }, lifetime);
        const timeout = setTimeout(() => {
          if (port === candidate) candidate.disconnect();
          resolve({ ok: false });
        }, 5000);
        candidate.onDisconnect.addListener(() => {
          clearTimeout(timeout);
          clearTimeout(expiry);
          if (port === candidate) { state.revoke(); port = undefined; }
          resolve({ ok: false });
        });
        candidate.onMessage.addListener(async message => {
          if (port !== candidate || typeof message?.id !== "string" ||
              message.id.toLowerCase() !== approval.id) return;
          if (!ready && message.kind === "ready") {
            ready = true;
            clearTimeout(timeout);
            resolve({ ok: true });
            return;
          }
          if (!ready || reading || message.kind !== "sample" || typeof message.includeText !== "boolean" ||
              !Number.isSafeInteger(message.sequence) || message.sequence !== lastSequence + 1 ||
              message.sequence > 16) return;
          lastSequence = message.sequence;
          reading = true;
          let sample;
          try { sample = await state.read(approval.id, message.includeText); } catch { sample = null; }
          reading = false;
          if (port === candidate) candidate.postMessage({ kind: "sampleResult", sequence: message.sequence, sample });
        });
        candidate.postMessage({ kind: "approved", ...approval });
      });
    } catch {
      if (visit === epoch) state.revoke();
      return { ok: false };
    }
  });
}

if (typeof browser !== "undefined") connect(browser);
