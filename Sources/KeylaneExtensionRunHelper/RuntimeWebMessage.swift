import JavaScriptCore

/// Same-context message channels over bounded JSON-compatible snapshots.
func installRuntimeWebMessage(in context: JSContext) {
    context.evaluateScript(#"""
    (() => {
      if (typeof globalThis.MessageChannel !== 'undefined' || typeof globalThis.MessagePort !== 'undefined') return;
      const token = {}, ports = new WeakMap(), limit = 256 * 1024, maxMessages = 1024;
      const state = port => { const s = ports.get(port); if (!s) throw new TypeError('Invalid MessagePort'); return s; };
      class ChannelMessageEvent extends Event {
        constructor(data) { super('message'); this.data = data; this.origin = ''; this.lastEventId = ''; this.source = null; this.ports = []; }
      }
      function schedule(port) {
        const s = state(port);
        if (!s.started || s.closed || s.scheduled || !s.queue.length) return;
        s.scheduled = true;
        queueMicrotask(() => {
          s.scheduled = false;
          if (s.closed || !s.started) return;
          const item = s.queue.shift(); if (!item) return;
          s.bytes -= item.bytes;
          port.dispatchEvent(new ChannelMessageEvent(item.value));
          schedule(port);
        });
      }
      class MessagePort extends EventTarget {
        constructor(key) { super(); if (key !== token) throw new TypeError('Illegal constructor'); ports.set(this, {peer:null, queue:[], bytes:0, started:false, closed:false, scheduled:false, handler:null, wrapper:null}); }
        postMessage(value, options) {
          const s = state(this);
          if (options !== undefined && options !== null && (Array.isArray(options) || options.transfer !== undefined)) throw new TypeError('Message transfer is not supported');
          if (s.closed || !s.peer || state(s.peer).closed) return;
          const destination = state(s.peer);
          const serialized = value === undefined ? undefined : JSON.stringify(value);
          if (serialized === undefined && value !== undefined) throw new TypeError('Message is not JSON-compatible');
          const bytes = serialized === undefined ? 0 : serialized.length * 2;
          if (destination.queue.length >= maxMessages || bytes > limit - destination.bytes) throw new RangeError('Message queue limit exceeded');
          const snapshot = serialized === undefined ? undefined : JSON.parse(serialized);
          destination.queue.push({ value:snapshot, bytes }); destination.bytes += bytes; schedule(s.peer);
        }
        start() { const s=state(this); if (!s.closed) { s.started=true; schedule(this); } }
        close() { const s=state(this); if (s.closed) return; s.closed=true; s.queue=[]; s.bytes=0; if (s.peer) state(s.peer).peer=null; s.peer=null; }
        addEventListener(type, callback, options) { super.addEventListener(type, callback, options); if (type === 'message' && callback != null) this.start(); }
        get onmessage() { return state(this).handler; }
        set onmessage(value) {
          const s=state(this);
          if (typeof value !== 'function') { if (s.wrapper) this.removeEventListener('message',s.wrapper); s.handler=null; s.wrapper=null; return; }
          s.handler=value;
          if (!s.wrapper) { s.wrapper=e => { const handler=state(this).handler; if (handler) handler.call(this,e); }; this.addEventListener('message',s.wrapper); }
        }
        get [Symbol.toStringTag]() { return 'MessagePort'; }
      }
      class MessageChannel {
        constructor() { const first=new MessagePort(token), second=new MessagePort(token); state(first).peer=second; state(second).peer=first; Object.defineProperties(this,{port1:{value:first,enumerable:true},port2:{value:second,enumerable:true}}); }
      }
      globalThis.MessagePort=MessagePort; globalThis.MessageChannel=MessageChannel;
    })();
    """#)
}
