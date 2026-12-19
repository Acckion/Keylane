import Foundation

/// Buffered HTTP clients. Transport and endpoint authorization stay with the reviewed host.
enum MacOSNodeHTTPClient {
    private static let root = MacOSNodeHTTPHeaders.root
    static let files: [MacOSExtensionBuild.File] = [
        .init(path: root + "/raw-denied.cjs", body: Data("exports.connect = () => { throw new Error('Raw sockets unavailable'); };".utf8)),
        .init(path: root + "/channel.cjs", body: Data(MacOSNodeSocketChannel.source.utf8)),
        .init(path: root + "/client.cjs", body: Data(source.utf8)),
        .init(path: root + "/http.cjs", body: Data("module.exports = require('./client.cjs')('http:');".utf8)),
        .init(path: root + "/https.cjs", body: Data("module.exports = require('./client.cjs')('https:');".utf8))
    ]
    private static let source = #"""
const { validateHeaderName, validateHeaderValue } = require('./index.js');
const EventEmitter = require('events').EventEmitter;
const { PassThrough } = require('stream');
const { Buffer } = require('buffer');
const limit = 256 * 1024;

class Agent extends EventEmitter {
  constructor(options) { super(); this.options = { ...options }; }
  addRequest() {}
  destroy() {}
}

// The reviewed fetch broker returns an already decoded, buffered response.
class IncomingMessage extends PassThrough {
  constructor(reply) {
    super();
    this.httpVersion = "1.1";
    this.statusCode = reply.status ?? 200;
    this.statusMessage = reply.statusText || '';
    this.url = reply.url || '';
    this.complete = true;
    this.headers = Object.create(null);
    this.rawHeaders = [];
    for (const [key, value] of (typeof reply.headers?.entries === 'function' ? reply.headers.entries() : Object.entries(reply.headers ?? {}))) {
      const name = key.toLowerCase();
      if (name === 'content-length' || name === 'content-encoding') continue;
      const values = name === 'set-cookie' ? value.split(/,\s*(?=[^,;\s=]+=)/) : [value];
      if (name === 'set-cookie') (this.headers[name] ??= []).push(...values);
      else this.headers[name] = value;
      for (const item of values) this.rawHeaders.push(name, item);
    }
  }
}

function target(input, options, scheme) {
  const url = input == null ? null : new URL(input);
  const protocol = url?.protocol ?? options.protocol ?? scheme;
  if (protocol !== 'http:' && protocol !== 'https:')
    throw new TypeError('Unexpected HTTP protocol');
  let host = String(options.hostname ?? options.host ?? url?.hostname ?? 'localhost');
  if (host.includes(':') && !host.startsWith('[') && host.split(':').length > 2) host = '[' + host + ']';
  const port = options.port ?? url?.port;
  if (!host || /[\\/?#@\s]/.test(host) || (port != null && !/^\d*$/.test(String(port))))
    throw new TypeError('Invalid HTTP authority');
  const path = String(options.path ?? (url ? url.pathname + url.search : '/'));
  if (!path.startsWith('/') || url?.username || url?.password || options.auth != null)
    throw new TypeError('Unsupported HTTP target');
  return new URL(protocol + '//' + host + (port ? ':' + port : '') + path);
}

class ClientRequest extends EventEmitter {
  #targetError;
  #socketPath;
  #headers = new Map();
  #chunks = [];
  #size = 0;
  #timer;
  #controller;
  #signal;
  #cancel;
  #closed = false;
  #ended = false;

  constructor(input, options, callback, scheme = 'http:', globalAgent) {
    super();
    if (typeof options === 'function') { callback = options; options = {}; }
    if (typeof input !== 'string' && !(input instanceof URL)) {
      options = { ...input, ...options };
      input = null;
    }
    options ??= {};
    try {
      const url = target(input, options, scheme);
      this.url = url.href;
      this.host = url.hostname;
      this.protocol = url.protocol;
      this.path = url.pathname + url.search;
    } catch (error) {
      // Deliver failures after end(), once the caller can attach its error listener.
      this.#targetError = error;
    }
    this.method = String(options.method ?? 'GET').toUpperCase();
    this.socketPath = this.#socketPath = options.socketPath;
    if (this.#socketPath != null && (scheme !== 'http:' || this.protocol !== 'http:'))
      this.#targetError = new Error('Unix socket requests require HTTP');
    this.writable = true;
    this.aborted = false;
    for (const [key, value] of Object.entries(options.headers ?? {})) this.setHeader(key, value);
    if (callback != null) this.once('response', callback);
    this.agent = options.agent ?? globalAgent;
    if (this.agent instanceof Agent) this.agent.addRequest(this, options);
    if (this.#closed) return;
    if (options.timeout) this.setTimeout(options.timeout);
    if (options.signal) {
      this.#signal = options.signal;
      this.#cancel = () => this.destroy(this.#signal.reason ?? new Error('Request aborted'));
      if (this.#signal.aborted) Promise.resolve().then(this.#cancel);
      else this.#signal.addEventListener('abort', this.#cancel, { once: true });
    }
  }

  get destroyed() { return this.#closed; }
  get writableEnded() { return this.#ended; }
  setHeader(name, value) {
    validateHeaderName(name);
    const text = Array.isArray(value) ? value.join(', ') : value === undefined ? undefined : String(value);
    validateHeaderValue(name, text);
    this.#headers.set(name.toLowerCase(), text);
    return this;
  }
  getHeader(name) { return this.#headers.get(String(name).toLowerCase()); }
  getHeaders() { return Object.fromEntries(this.#headers); }
  removeHeader(name) { this.#headers.delete(String(name).toLowerCase()); }
  _implicitHeader() {}
  setNoDelay() { return this; }
  setSocketKeepAlive() { return this; }
  flushHeaders() {}
  write(chunk, encoding) {
    if (this.#closed || this.#ended) throw new Error('HTTP request is no longer writable');
    if (typeof chunk !== 'string' && !(chunk instanceof Uint8Array)) throw new TypeError('Expected string or byte buffer');
    const bytes = Buffer.from(chunk, encoding);
    if (bytes.length) {
      if (bytes.length > limit - this.#size || this.#chunks.length >= 1024) throw new RangeError('HTTP body limit exceeded');
      this.#size += bytes.length;
      this.#chunks.push(bytes);
    }
    return true;
  }
  end(chunk, encoding, callback) {
    if (this.#ended || this.#closed) return this;
    if (typeof chunk === 'function') { callback = chunk; chunk = undefined; }
    if (typeof encoding === 'function') { callback = encoding; encoding = undefined; }
    if (chunk != null) this.write(chunk, encoding);
    if (callback) this.once('finish', callback);
    this.#ended = true;
    this.writable = false;
    this._implicitHeader();
    Promise.resolve().then(() => this.#send()).catch(err => this.destroy(err));
    return this;
  }
  #clearTimer() {
    if (this.#timer !== undefined) globalThis.clearTimeout(this.#timer);
    this.#timer = undefined;
  }
  setTimeout(ms, callback) {
    this.#clearTimer();
    if (this.#closed) return this;
    if (typeof globalThis.setTimeout !== 'function' || typeof globalThis.clearTimeout !== 'function')
      throw new Error('HTTP timers unavailable');
    if (callback) this.once('timeout', callback);
    this.#timer = globalThis.setTimeout(() => { if (!this.#closed) this.emit('timeout'); }, ms);
    return this;
  }
  abort() { this.aborted = true; return this.destroy(); }
  destroy(err) {
    if (this.#closed) return this;
    this.#closed = true;
    this.writable = false;
    this.#chunks = [];
    this.#clearTimer();
    this.#signal?.removeEventListener('abort', this.#cancel);
    this.#controller?.abort();
    try { if (err != null) this.emit('error', err instanceof Error ? err : new Error(String(err))); }
    finally { this.emit('close'); }
    return this;
  }
  #upgrade() {
    const headers = this.getHeaders();
    const key = headers['sec-websocket-key'];
    const allowed = new Set(['upgrade', 'connection', 'sec-websocket-version', 'sec-websocket-key',
      'sec-websocket-protocol', 'sec-websocket-extensions']);
    if (this.method !== 'GET' || this.#size || !this.url.startsWith('https://') ||
        headers.upgrade.toLowerCase() !== 'websocket' || headers.connection?.toLowerCase() !== 'upgrade' ||
        headers['sec-websocket-version'] !== '13' || !/^[A-Za-z0-9+/]{22}==$/.test(key) ||
        Object.keys(headers).some(name => !allowed.has(name)) || !this.listenerCount('upgrade') ||
        typeof globalThis.WebSocket !== 'function')
      throw new Error('Unsupported WebSocket upgrade');
    // Only the guest-facing hop uses the package nonce. The broker verifies the
    // remote handshake with its own nonce before the open event can fire.
    const accept = require('crypto').createHash('sha1')
      .update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
    const protocols = headers['sec-websocket-protocol']?.split(',').map(p => p.trim()) ?? [];
    const ws = new globalThis.WebSocket('wss:' + this.url.slice(6), protocols);
    this.#controller = { abort: () => ws.close() };
    const fail = () => this.destroy(new Error('WebSocket upgrade failed'));
    ws.addEventListener('error', fail);
    ws.addEventListener('close', fail);
    ws.addEventListener('open', () => {
      if (this.#closed) return;
      ws.removeEventListener('error', fail);
      ws.removeEventListener('close', fail);
      this.#controller = undefined;
      this.#clearTimer();
      this.#signal?.removeEventListener('abort', this.#cancel);
      const reply = { upgrade: 'websocket', connection: 'Upgrade', 'sec-websocket-accept': accept };
      if (ws.protocol) reply['sec-websocket-protocol'] = ws.protocol;
      const channel = require('./channel.cjs')(ws);
      this.socket = channel;
      try {
        this.emit('upgrade', { statusCode: 101, headers: reply }, channel, Buffer.alloc(0));
      } catch (error) {
        channel.destroy();
        this.destroy(error);
        return;
      }
      this.destroy();
    });
  }
  async #send() {
    if (this.#closed) return;
    if (this.#targetError) throw this.#targetError;
    this.emit('finish');
    if (this.#closed) return;
    const socketPath = this.#socketPath;
    const unix = socketPath != null;
    if (this.method === 'CONNECT' || (unix && (typeof socketPath !== 'string' ||
        !socketPath.startsWith('/') || socketPath.includes('\0') || this.#headers.has('upgrade') ||
        typeof globalThis.__keylaneUnixHTTP !== 'function')))
      throw new Error('HTTP sockets and protocol upgrades unavailable');
    // Reject oversized request fields locally so one invalid call cannot invalidate a view frame.
    if (unix && (Buffer.byteLength(socketPath) >= 104 || Buffer.byteLength(this.url) > 2048 ||
        this.method.length > 8 || this.#size > 4096 || this.#headers.size > 8 ||
        [...this.#headers].some(([name, value]) => Buffer.byteLength(name) > 32 || Buffer.byteLength(value) > 512)))
      throw new RangeError('Unix HTTP request limit exceeded');
    if (this.#headers.has('upgrade')) return this.#upgrade();
    if (!unix && typeof globalThis.fetch !== 'function') throw new Error('Reviewed fetch unavailable');
    this.removeHeader('accept-encoding');
    const headers = this.getHeaders();
    const body = this.#size ? Buffer.concat(this.#chunks) : undefined;
    this.#chunks = [];
    if (typeof AbortController === 'function') this.#controller = new AbortController();
    const signal = this.#controller?.signal;
    const reply = unix
      ? await globalThis.__keylaneUnixHTTP({
          socketPath, url: this.url, method: this.method, headers, body: body?.toString('base64')
        }, signal)
      : await globalThis.fetch(this.url, { method: this.method, headers, body, signal });
    if (this.#closed) return;
    const bytes = unix ? Buffer.from(reply.body ?? '', 'base64') : await reply.arrayBuffer();
    if (this.#closed) return;
    this.#controller = undefined;
    this.#clearTimer();
    if (bytes.byteLength > limit) throw new RangeError('HTTP response limit exceeded');
    const response = new IncomingMessage(reply);
    this.emit('response', response);
    if (this.#closed || response.destroyed) { response.destroy(); this.destroy(); return; }
    response.end(Buffer.from(bytes));
    Promise.resolve().then(() => this.destroy());
  }
}


module.exports = function createHTTP(protocol) {
  const globalAgent = new Agent();
  const request = (input, options, callback) => new ClientRequest(input, options, callback, protocol, globalAgent);
  const get = (...args) => request(...args).end();
  return { request, get, Agent, globalAgent, ClientRequest, IncomingMessage,
    validateHeaderName, validateHeaderValue, STATUS_CODES: {}, METHODS: [] };
};
"""#
}
