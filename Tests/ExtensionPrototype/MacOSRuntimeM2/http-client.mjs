import http from 'http';
import https from 'https';
import * as nodeHTTP from 'node:http';
import * as nodeHTTPS from 'node:https';
import { Buffer } from 'node:buffer';
import { PassThrough } from 'node:stream';

function ok(test, label) { if (!test) throw Error(label); }
// Only local Promise jobs can advance this fixture. Never wait on a host timer.
async function drain() { for (let i = 0; i < 32; ++i) await Promise.resolve(); }
function observe(req) {
  const seen = { errors: [], responses: 0, closes: 0 };
  req.on('error', e => seen.errors.push(e));
  req.on('response', () => ++seen.responses);
  req.on('close', () => ++seen.closes);
  return seen;
}

export async function check() {
  const saved = Object.getOwnPropertyDescriptor(globalThis, 'fetch');
  const calls = [];
  const reply = () => new Response(new Uint8Array([255, 0, 128]), {
    status: 201, headers: { 'X-Probe': 'ok', 'Content-Length': '3', 'Content-Encoding': 'identity' }
  });
  let respond = reply;
  const fake = async (url, init) => {
    calls.push({ url: String(url), ...init });
    return respond();
  };
  try {
    globalThis.fetch = fake;
    ok(globalThis.fetch === fake, 'mock installation');
    for (const [api, alias, protocol] of [[http, nodeHTTP, 'http:'], [https, nodeHTTPS, 'https:']]) {
      for (const name of ['request','get','Agent','IncomingMessage','ClientRequest','globalAgent','validateHeaderName','validateHeaderValue']) {
        ok(api[name] && api[name] === alias[name], protocol + name);
      }
      ok(api.globalAgent instanceof api.Agent, 'global agent');
      const url = protocol + '//fixture.invalid:8081/data?q=0';
      const spec = { hostname: 'fixture.invalid', port: 8081, path: '/data?q=0' };
      let hooks = 0, stamped = 0, callbackCount = 0, message;
      class ProbeAgent extends api.Agent {
        addRequest(client, options) {
          ++hooks;
          ok(options.agent === this && client.method === 'POST', 'agent options');
          const previous = client._implicitHeader;
          client._implicitHeader = function () {
            ++stamped;
            this.setHeader('X-Late', 'yes');
            previous.call(this);
          };
        }
      }
      const agent = new ProbeAgent({ keepAlive: true });
      const start = calls.length;
      const events = [], chunks = [];
      const req = alias.request(new URL(url), {
        method: 'post', agent, headers: { 'X-Drop': 'old', 'Accept-Encoding': 'gzip' }
      }, res => {
        ++callbackCount;
        message = res;
        events.push('response');
        res.on('data', part => { chunks.push(part); events.push('data'); });
        res.on('end', () => events.push('end'));
      });
      const seen = observe(req);
      ok(req instanceof api.ClientRequest && req.writable && !req.writableEnded, 'client state');
      ok(req.protocol === protocol && req.host === spec.hostname && req.path === spec.path, 'URL fields');
      ok(agent.options.keepAlive && hooks === 1 && req.getHeader('x-drop') === 'old', 'agent and headers');
      req.removeHeader('X-DROP');
      ok(req.setHeader('X-Test', ['a','b']) === req && req.getHeaders()['x-test'] === 'a, b', 'array header');
      ok(req.setNoDelay().setSocketKeepAlive() === req, 'socket compatibility');
      req.flushHeaders();
      ok(req.write(new Uint8Array([1,0,255,2]).subarray(1,3)) && req.write('a'), 'writes');
      ok(calls.length === start, 'buffer until end');
      let finished = 0;
      ok(req.end(Buffer.from([128]), () => ++finished) === req && req.writableEnded, 'end');
      req.end();
      await drain();
      ok(calls.length === start + 1 && stamped === 1 && finished === 1, 'single send');
      const sent = calls[start], headers = new Headers(sent.headers);
      ok(sent.url === url && sent.method === 'POST' && Buffer.from(sent.body).toString('hex') === '00ff6180', 'binary payload');
      ok(headers.get('x-late') === 'yes' && headers.get('x-test') === 'a, b' && !headers.has('x-drop') && !headers.has('accept-encoding'), 'wire headers');
      ok(!seen.errors.length && seen.responses === 1 && seen.closes === 1 && callbackCount === 1, 'response lifecycle');
      ok(message instanceof api.IncomingMessage && message instanceof PassThrough && message.httpVersion === "1.1" && message.complete, 'response type');
      ok(message.statusCode === 201 && message.headers['x-probe'] === 'ok', 'response metadata');
      ok(!('content-length' in message.headers) && !('content-encoding' in message.headers) && message.rawHeaders.includes('ok'), 'decoded headers');
      ok(events.join() === 'response,data,end' && chunks.every(x => Buffer.isBuffer(x)) && Buffer.concat(chunks).toString('hex') === 'ff0080', 'response bytes');
      agent.destroy();

      for (const send of [
        cb => api.get(spec, cb),
        cb => alias.get(url, { agent: false }, cb),
        cb => api.request(url, cb).end(),
        cb => alias.request(spec, cb).end()
      ]) {
        let hits = 0;
        const index = calls.length;
        const get = send(res => { ++hits; res.resume(); });
        const outcome = observe(get);
        await drain();
        ok(get.writableEnded && hits === 1 && outcome.responses === 1 && !outcome.errors.length && outcome.closes === 1, 'GET lifecycle');
        ok(calls.length === index + 1 && calls[index].url === url && calls[index].method === 'GET' && calls[index].body == null, 'GET options');
      }
    }

    const url = 'https://fixture.invalid/late';
    for (const cancel of ['abort', 'destroy']) {
      let resolve;
      respond = () => new Promise(done => { resolve = done; });
      const req = https.get(url);
      const seen = observe(req);
      await drain();
      ok(typeof resolve === 'function', 'pending request');
      const reason = Error('cancelled');
      if (cancel === 'abort') req.abort();
      else req.destroy(reason);
      req.destroy();
      resolve(reply());
      await drain();
      ok(!seen.responses && seen.closes === 1, 'cancelled response suppressed');
      ok(cancel === 'abort' ? !seen.errors.length : seen.errors.length === 1 && seen.errors[0] === reason, 'cancel error');
    }
    respond = () => { throw Error('fake rejection'); };
    const failed = observe(nodeHTTPS.get(url));
    await drain();
    ok(failed.errors.length === 1 && failed.errors[0].message === 'fake rejection' && !failed.responses, 'fetch rejection');
    const before = calls.length;
    const early = https.request(url);
    const stopped = observe(early);
    early.abort();
    early.end();
    await drain();
    ok(!stopped.responses && !stopped.errors.length && stopped.closes === 1 && calls.length === before, 'abort before end');
    for (const options of [{socketPath: '/synthetic'}, {headers: {Upgrade: 'websocket'}}]) {
      const blocked = observe(https.get(url, options));
      await drain();
      ok(blocked.errors.length === 1 && !blocked.responses && calls.length === before, 'unsupported transports');
    }
    for (const target of ['not a URL', 'file:///local', 'http://bad host']) {
      const failed = observe(http.get(target));
      await drain();
      ok(failed.errors.length === 1 && !failed.responses && calls.length === before, 'invalid URL async refusal');
    }
    const raw = new http.IncomingMessage({headers:{'set-cookie':'a=1; Expires=Tue, 01 Jan 2030 00:00:00 GMT, b=two'}});
    ok(http.Agent === https.Agent && http.ClientRequest === https.ClientRequest && raw instanceof https.IncomingMessage, 'shared classes');
    ok(raw.statusCode === 200 && raw.headers['set-cookie'].length === 2 && raw.rawHeaders[3] === 'b=two', 'cookie boundaries');
    const ctrl = new AbortController();
    ctrl.abort();
    const cancelled = observe(https.get(url, { signal: ctrl.signal }));
    await drain();
    ok(cancelled.errors.length === 1 && calls.length === before, 'pre-aborted');
    const queued = new Map();
    const oldSet = globalThis.setTimeout, oldClear = globalThis.clearTimeout;
    try {
      globalThis.setTimeout = (cb, ms) => { queued.set(ms,cb); return ms; };
      globalThis.clearTimeout = id => queued.delete(id);
      const timed = http.request('http://example.invalid');
      let hits = 0;
      timed.setTimeout(10).setTimeout(20, () => hits++);
      ok(queued.size === 1 && queued.has(20), 'timer replacement');
      queued.get(20)();
      timed.destroy();
      ok(hits === 1 && !queued.size, 'timer cleanup');
    } finally {
      globalThis.setTimeout = oldSet;
      globalThis.clearTimeout = oldClear;
    }
    globalThis.fetch = undefined;
    const absent = observe(https.get(url));
    await drain();
    ok(absent.errors.length === 1 && !absent.responses, 'missing fetch');
  } finally {
    if (saved) Object.defineProperty(globalThis, 'fetch', saved);
    else delete globalThis.fetch;
  }
}
