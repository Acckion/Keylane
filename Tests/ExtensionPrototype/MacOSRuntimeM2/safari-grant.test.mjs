import assert from "node:assert/strict";
import test from "node:test";
import { connect, createSafariGrant } from "../../../Extensions/KeylaneSafari/background.js";

function event() {
  let handler;
  return { addListener(value) { handler = value; }, send(...args) { return handler(...args); } };
}

function fixture() {
  let now = 10, next = 0, reads = 0;
  const tab = { active: true, id: 42, windowId: 7, url: "https://fixture.invalid/private?example=1" };
  const events = { onActivated: event(), onUpdated: event(), onRemoved: event() };
  const windowFocus = event();
  let fingerprint = "document-first", text = "synthetic text";
  let beforeSample = () => {};
  const api = {
    tabs: {
      ...events, async query() { return [{ ...tab }]; },
      async get(id) { assert.equal(id, tab.id); return { ...tab }; },
    },
    windows: { onFocusChanged: windowFocus },
    scripting: { async executeScript({ target, args }) {
      assert.deepEqual(target, { tabId: tab.id, frameIds: [0] });
      reads++;
      beforeSample();
      return [{ frameId: 0, result: { fingerprint, href: tab.url, ...(args[0] ? {text} : {}) } }];
    } },
  };
  const bridge = createSafariGrant(api, () => now, () => "synthetic-" + ++next);
  return { api, bridge, events, windowFocus, tab, reads: () => reads, later: delta => { now += delta; },
    update: value => { fingerprint = value; }, oversized: () => { text = "😃".repeat(769); },
    onSample: action => { beforeSample = action; } };
}

test("explicit approval limits disclosure to one active HTTPS top-level document", async () => {
  const f = fixture();
  assert.equal(await f.bridge.read("synthetic-1", true), null);
  assert.equal(f.reads(), 0);
  const grant = await f.bridge.approve();
  assert.deepEqual(grant, {id: "synthetic-1", origin: "https://fixture.invalid"});
  assert.deepEqual(await f.bridge.read(grant.id, false), grant);
  assert.deepEqual(await f.bridge.read(grant.id, true), {...grant, text: "synthetic text"});
  assert.equal(await f.bridge.read("different-document", true), null);
  f.oversized();
  assert.equal(await f.bridge.read(grant.id, true), null);
  f.tab.incognito = true;
  assert.equal(await f.bridge.read(grant.id, true), null);
  assert.equal(await f.bridge.approve(), null);
});

test("one-shot native relay gates reads and suppresses a reply after revocation", async () => {
  const f = fixture(), posted = [], popup = {url: "safari-web-extension://fixture/popup.html"};
  const onMessage = event();
  let finishOffer, finishLate, markOffered, markSampled, markLatePoll;
  const offer = new Promise(resolve => { markOffered = resolve; });
  const sampled = new Promise(resolve => { markSampled = resolve; });
  const latePoll = new Promise(resolve => { markLatePoll = resolve; });
  let polls = 0, id;
  f.api.runtime = { onMessage, getURL: _ => popup.url, async sendNativeMessage(_, message) {
    posted.push(message);
    switch (message.kind) {
    case "approved":
      id = message.id;
      markOffered(message);
      return new Promise(resolve => { finishOffer = resolve; });
    case "poll":
      if (++polls === 1) return {kind: "sample", id: id.toUpperCase(), sequence: 1, includeText: true};
      markLatePoll();
      return new Promise(resolve => { finishLate = resolve; });
    case "sampleResult":
      markSampled(message);
      return {kind: "accepted", id};
    case "revoked": return {kind: "accepted", id};
    }
  }};
  connect(f.api);
  assert.equal(await onMessage.send({kind: "approve"}, {url: "https://fixture.invalid/popup.html"}), undefined);
  assert.equal(f.reads(), 0);
  const approval = onMessage.send({kind: "approve"}, popup);
  const offered = await offer;
  assert.equal(offered.origin, "https://fixture.invalid");
  assert.deepEqual(posted.map(frame => frame.kind), ["approved"]);
  assert.equal(f.reads(), 1); // Document fingerprint only.
  finishOffer({kind: "ready", id: id.toUpperCase()});
  assert.deepEqual(await approval, {ok: true});
  assert.equal((await sampled).sample.text, "synthetic text");
  await latePoll;
  assert.deepEqual(await onMessage.send({kind: "revoke"}, popup), {ok: true});
  finishLate({kind: "sample", id, sequence: 2, includeText: true});
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(f.reads(), 2);
  assert.equal(posted.filter(frame => frame.kind === "sampleResult").length, 1);
});

test("navigation, activation, document fingerprint, expiry and revocation invalidate grants", async () => {
  const f = fixture();
  let grant = await f.bridge.approve();
  f.events.onUpdated.send(f.tab.id, {status: "loading"});
  assert.equal(await f.bridge.read(grant.id, true), null);
  grant = await f.bridge.approve();
  f.windowFocus.send(-1);
  assert.ok(await f.bridge.read(grant.id, true));
  f.windowFocus.send(99);
  assert.equal(await f.bridge.read(grant.id, true), null);
  grant = await f.bridge.approve();
  f.events.onActivated.send({tabId: 19, windowId: f.tab.windowId});
  assert.equal(await f.bridge.read(grant.id, true), null);
  grant = await f.bridge.approve();
  f.update("same-origin-new-document");
  assert.equal(await f.bridge.read(grant.id, true), null);
  grant = await f.bridge.approve();
  f.later(60_000);
  assert.equal(await f.bridge.read(grant.id, true), null);
  grant = await f.bridge.approve();
  f.onSample(() => f.bridge.revoke());
  assert.equal(await f.bridge.read(grant.id, true), null);
  f.onSample(() => f.events.onUpdated.send(f.tab.id, {status: "loading"}));
  assert.equal(await f.bridge.approve(), null);
});
