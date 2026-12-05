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
    isLive(id) { return grant?.id === id && live(grant); },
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

export function connect(api, pause = delay => new Promise(resolve => setTimeout(resolve, delay))) {
  const state = createSafariGrant(api);
  let activeApproval;
  let epoch = 0;
  const native = message => api.runtime.sendNativeMessage("org.keylane.launcher", message);
  const matches = (reply, id) => typeof reply?.id === "string" && reply.id.toLowerCase() === id;

  async function polling(approval, visit) {
    const {id} = approval;
    const deadline = performance.now() + lifetime;
    let idleDelay = 250, sequence = 0;
    try {
      while (epoch === visit && state.isLive(id) && performance.now() < deadline) {
        const request = await native({kind: "poll", id});
        if (epoch !== visit || !state.isLive(id) || !matches(request, id)) break;
        if (request.kind === "idle") {
          await pause(idleDelay);
          idleDelay = Math.min(idleDelay * 2, 1000);
          continue;
        }
        if (request.kind !== "sample" || request.sequence !== sequence + 1 || request.sequence > 16 ||
            typeof request.includeText !== "boolean") break;
        sequence++;
        const sample = await state.read(id, request.includeText);
        if (epoch !== visit || !state.isLive(id)) break;
        const response = await native({kind: "sampleResult", id, sequence, sample});
        if (!sample || !matches(response, id) || response.kind !== "accepted") break;
        idleDelay = 250;
      }
    } catch {} finally {
      if (epoch === visit) {
        activeApproval = undefined;
        state.revoke();
      }
      // Idempotent on the Swift side and unable to revoke a newer offer.
      try { await native({kind: "revoked", id}); } catch {}
    }
  }

  api.runtime.onMessage.addListener(async (message, sender) => {
    if (sender.url !== api.runtime.getURL("popup.html")) return undefined;
    if (message?.kind !== "approve" && message?.kind !== "revoke") return {ok: false};
    const visit = ++epoch;
    const previous = activeApproval;
    activeApproval = undefined;
    state.revoke();
    if (previous) {
      try { await native({kind: "revoked", id: previous.id}); } catch {}
    }
    if (message.kind === "revoke") return {ok: true};
    if (visit !== epoch) return {ok: false};
    try {
      const approval = await state.approve();
      if (!approval || visit !== epoch) return {ok: false};
      activeApproval = approval;
      const ready = await native({kind: "approved", ...approval});
      if (visit !== epoch || ready?.kind !== "ready" || !matches(ready, approval.id)) {
        if (visit === epoch) { activeApproval = undefined; state.revoke(); }
        try { await native({kind: "revoked", id: approval.id}); } catch {}
        return {ok: false};
      }
      void polling(approval, visit);
      return {ok: true};
    } catch {
      if (visit === epoch) {
        const offered = activeApproval;
        state.revoke();
        activeApproval = undefined;
        if (offered) { try { await native({kind: "revoked", id: offered.id}); } catch {} }
      }
      return {ok: false};
    }
  });
}

if (typeof browser !== "undefined") connect(browser);
