enum MacOSNodeSocketChannel {
    static let source = #"""
const { Buffer } = require('buffer');
const { EventEmitter } = require('events');
module.exports = createWSChannel;

// Adapt npm ws's client frames to the already authorized message transport.
function createWSChannel(ws) {
  const socket = new EventEmitter();
  const maxMessage = 4096, highWater = 16384;
  const incoming = [];
  let paused = false, queued = 0, timer, closing = false;
  let pending = Buffer.alloc(0), fragments = Buffer.alloc(0), kind = 0;
  const defer = fn => Promise.resolve().then(fn);
  ws.binaryType = 'arraybuffer';
  socket.destroyed = false;
  socket._readableState = { endEmitted: false };
  socket._writableState = {
    get length() { return socket.destroyed ? 0 : pending.length + fragments.length + ws.bufferedAmount; }
  };
  socket.cork = socket.uncork = () => {};
  socket.pause = () => { paused = true; return socket; };
  socket.isPaused = () => paused;
  socket.read = () => {
    if (!queued) return null;
    const data = Buffer.concat(incoming);
    incoming.length = queued = 0;
    return data;
  };
  socket.resume = () => {
    paused = false;
    while (!paused && queued && !socket.destroyed) {
      const data = incoming.shift();
      queued -= data.length;
      socket.emit('data', data);
    }
    return socket;
  };

  function receive(op, bytes) {
    if (socket.destroyed) return;
    if (bytes.length > maxMessage) return socket.destroy(new RangeError('WebSocket message limit'));
    const header = Buffer.alloc(bytes.length < 126 ? 2 : 4);
    header[0] = 128 | op;
    header[1] = Math.min(bytes.length, 126);
    if (header.length === 4) header.writeUInt16BE(bytes.length, 2);
    const frame = Buffer.concat([header, bytes]);
    if (!paused) socket.emit('data', frame);
    else if (queued + frame.length > highWater) socket.destroy(new RangeError('WebSocket read limit'));
    else { incoming.push(frame); queued += frame.length; }
  }

  function onMessage({ data }) {
    receive(typeof data === 'string' ? 1 : 2, Buffer.from(data));
  }
  function onError() { socket.destroy(new Error('WebSocket transport failed')); }
  function onClose({ code, reason }) {
    closing = true;
    if (code === 1005) receive(8, Buffer.alloc(0));
    else if (code && code !== 1006) {
      const status = Buffer.alloc(2);
      status.writeUInt16BE(code);
      receive(8, Buffer.concat([status, Buffer.from(reason || '')]));
    }
    // ws reads paused bytes (including the peer close frame) on socket close.
    if (!queued && !socket.destroyed) {
      socket._readableState.endEmitted = true;
      socket.emit('end');
    }
    socket.destroy();
  }
  ws.addEventListener('message', onMessage);
  ws.addEventListener('error', onError);
  ws.addEventListener('close', onClose);
  socket.destroy = error => {
    if (socket.destroyed) return socket;
    socket.destroyed = true;
    if (timer !== undefined) clearTimeout(timer);
    ws.removeEventListener('message', onMessage);
    ws.removeEventListener('error', onError);
    ws.removeEventListener('close', onClose);
    if (ws.readyState < 2) ws.close();
    defer(() => {
      if (error) socket.emit('error', error);
      socket.emit('close', !!error);
    });
    return socket;
  };
  socket.end = () => {
    if (!closing && !socket.destroyed) { closing = true; ws.close(); }
    return socket;
  };

  function parse() {
    while (pending.length >= 2) {
      const op = pending[0] & 15, fin = !!(pending[0] & 128);
      const tag = pending[1] & 127;
      if ((closing && op !== 8) || pending[0] & 112 || !(pending[1] & 128) || tag === 127 ||
          (op >= 8 && (!fin || tag > 125))) throw new Error('Invalid WebSocket frame');
      const start = tag === 126 ? 8 : 6;
      if (pending.length < start) return;
      const size = tag === 126 ? pending.readUInt16BE(2) : tag;
      if (size > maxMessage || (tag === 126 && size < 126)) throw new RangeError('Invalid frame size');
      if (pending.length < start + size) return;
      const bytes = pending.subarray(start, start + size);
      for (let i = 0; i < size; i++) bytes[i] ^= pending[start - 4 + (i % 4)];
      pending = pending.subarray(start + size);
      if (op === 8) {
        if (size === 1) throw new Error('Invalid close payload');
        closing = true;
        if (ws.readyState === 1) ws.close(size ? bytes.readUInt16BE() : 1000, bytes.subarray(2).toString());
        continue;
      }
      if (op === 9 || op === 10) {
        // The reviewed transport exposes no native ping/pong. Never fake peer liveness.
        throw new Error('WebSocket control frames unavailable');
      }
      if (op > 2 || (op === 0) !== !!kind) throw new Error('Invalid WebSocket continuation');
      if (op) kind = op;
      if (fragments.length + size > maxMessage) throw new RangeError('WebSocket message limit');
      fragments = Buffer.concat([fragments, bytes]);
      if (fin) {
        const value = kind === 1 ? fragments.toString() : fragments;
        fragments = Buffer.alloc(0);
        kind = 0;
        ws.send(value);
      }
    }
  }

  function checkDrain() {
    timer = undefined;
    if (socket.destroyed) return;
    if (ws.bufferedAmount < highWater) socket.emit('drain');
    else timer = setTimeout(checkDrain, 10);
  }
  socket.write = (chunk, encoding, callback) => {
    if (typeof encoding === 'function') callback = encoding;
    try {
      if (socket.destroyed) throw new Error('Socket closed');
      if (chunk.length > highWater) throw new RangeError('WebSocket write limit');
      pending = Buffer.concat([pending, Buffer.from(chunk)]);
      parse();
    } catch (error) {
      if (callback) defer(() => callback(error));
      socket.destroy(error);
      return false;
    }
    if (callback) defer(() => callback());
    if (ws.bufferedAmount < highWater) return true;
    if (timer === undefined) timer = setTimeout(checkDrain, 10);
    return false;
  };
  return socket;
}
"""#
}
