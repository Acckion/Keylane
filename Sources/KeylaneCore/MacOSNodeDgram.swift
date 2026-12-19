import Foundation

/// Guest-only mDNS query adapter. The host bridge independently authorizes each name.
enum MacOSNodeDgram {
    static let root = "node_modules/@keylane/node-dgram"
    static let file = MacOSExtensionBuild.File(path: root + "/index.js", body: Data(source.utf8))
    private static let source = #"""
const { Buffer } = require('buffer');
const { EventEmitter } = require('events');
const defer = action => Promise.resolve().then(action);

// One ordinary query, one LDH label, the local suffix and a four-byte question tail.
// The fixed shape rejects pointers, extra records and trailing bytes before host access.
function localQuestion(bytes, start, size) {
  if (!(bytes instanceof Uint8Array) || !Number.isSafeInteger(start) || start < 0 ||
      !Number.isSafeInteger(size) || size < 25 || size > 87 || start + size > bytes.length) return;
  const data = Buffer.alloc(size);
  data.set(bytes.subarray(start, start + size));
  if (data[5] !== 1 || data[12] !== size - 24) return;
  for (const i of [2,3,4,6,7,8,9,10,11]) if (data[i]) return;
  if (data[size-11] !== 5 || data[size-5] !== 0 || data[size-4] !== 0 ||
      ![1,255].includes(data[size-3]) || (data[size-2] & 127) || data[size-1] !== 1) return;
  const label = String.fromCharCode(...data.subarray(13, size-11));
  const zone = String.fromCharCode(...data.subarray(size-10, size-5));
  if (!/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/i.test(label) || zone.toLowerCase() !== 'local') return;
  return { data, host: label.toLowerCase() + '.local' };
}

function reply(data, addresses) {
  if (!Array.isArray(addresses)) return;
  const records = [];
  for (const ip of addresses.slice(0, 8)) {
    if (typeof ip !== 'string' || ip.length > 15) continue;
    const parts = ip.split('.');
    if (parts.length === 4 && parts.every(s => /^(0|[1-9][0-9]{0,2})$/.test(s) && +s <= 255))
      records.push(parts.map(Number));
  }
  if (!records.length) return;
  const owner = data.subarray(12, data.length - 4);
  const result = Buffer.alloc(data.length + records.length * (owner.length + 14));
  result.set(data);
  result[2] = 0x84;
  result[7] = records.length;
  let cursor = data.length;
  for (const ip of records) {
    result.set(owner, cursor);
    cursor += owner.length;
    result.set([0,1, 0,1, 0,0,0,120, 0,4, ...ip], cursor);
    cursor += 14;
  }
  return result;
}

class Socket extends EventEmitter {
  constructor(options, listener) {
    super();
    this.port = 5353;
    this.closed = false;
    const handler = typeof options === 'function' ? options : listener;
    if (handler) this.on('message', handler);
  }
  bind(...args) {
    if (this.closed) throw new Error('Socket closed');
    if (typeof args[0] === 'number') this.port = args[0];
    const callback = args[args.length - 1];
    if (typeof callback === 'function') this.once('listening', callback);
    defer(() => { if (!this.closed) this.emit('listening'); });
    return this;
  }
  address() { return { family: 'IPv4', port: this.port, address: '0.0.0.0' }; }
  close(callback) {
    if (!this.closed) {
      this.closed = true;
      if (callback) this.once('close', callback);
      defer(() => this.emit('close'));
    }
    return this;
  }
  send(bytes, ...args) {
    if (this.closed) throw new Error('Socket closed');
    const callback = typeof args[args.length - 1] === 'function' ? args.pop() : undefined;
    const [start = 0, size = bytes?.length, port, target] =
      args.length <= 2 ? [0, bytes?.length, ...args] : args;
    if (port !== 5353) throw new Error('Only mDNS queries are supported');
    const question = target === '224.0.0.251' && localQuestion(bytes, start, size);
    if (question) {
      // Start the authorized lookup during send. Closing suppresses its eventual reply.
      (async () => globalThis.__keylaneResolveLocal(question.host))()
        .then(addresses => {
          if (this.closed) return;
          const payload = reply(question.data, addresses);
          if (payload) this.emit('message', payload, {
            family: 'IPv4', size: payload.length, address: '127.0.0.1', port: this.port
          });
        }, () => {}); // Denied and unresolved names produce no answer.
    }
    if (callback) callback(null, size);
    return this;
  }
  addMembership() {}
  dropMembership() {}
  setMulticastTTL() {}
  setMulticastLoopback() {}
  setMulticastInterface() {}
  setTTL() {}
  ref() { return this; }
  unref() { return this; }
}
module.exports = { Socket, createSocket: (options, listener) => new Socket(options, listener) };
"""#
}
