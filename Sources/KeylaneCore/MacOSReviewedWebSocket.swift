/// The reviewed host supplies socketRequest and enforces destination and session policy.
enum MacOSReviewedWebSocket {
    static let source = #"""
    const GuestWebSocket = (() => {
      const byteLength = value => new TextEncoder().encode(value).byteLength;
      const states = { CONNECTING: 0, OPEN: 1, CLOSING: 2, CLOSED: 3 };
      class WebSocket extends EventTarget {
        #state = states.CONNECTING;
        #url;
        #protocol = "";
        #id;
        #pending = 0;
        #writes = Promise.resolve();
        #closing = false;
        binaryType = "arraybuffer";

        constructor(input, protocols = []) {
          super();
          const raw = String(input);
          if (raw.length > 2048 || !/^wss:\/\/[^/?#]+/i.test(raw) || /[\x00-\x20#\\]/.test(raw) || /^wss:\/\/[^/?]*@/i.test(raw))
            throw new SyntaxError("Expected a secure WebSocket URL");
          this.#url = raw;
          const offered = Array.isArray(protocols) ? Array.from(protocols, String) : [String(protocols)];
          if (offered.length > 16 || offered.some(p => p.length > 128) || new Set(offered).size !== offered.length || offered.some(p => !/^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/.test(p)))
            throw new SyntaxError("Invalid WebSocket protocols");
          for (const type of ["open", "message", "error", "close"]) {
            const key = "on" + type;
            this[key] = null;
            super.addEventListener(type, event => {
              const callback = this[key];
              if (typeof callback === "function") callback.call(this, event);
            });
          }
          this.#connect(offered).catch(() => this.#fail());
        }

        get readyState() { return this.#state; }
        get url() { return this.#url; }
        get protocol() { return this.#protocol; }
        get extensions() { return ""; }
        get bufferedAmount() { return this.#pending; }

        #emit(type, fields) {
          super.dispatchEvent(Object.assign(new Event(type), fields));
        }
        #finish(code, reason, abnormal) {
          if (this.#state === states.CLOSED) return;
          this.#state = states.CLOSED;
          this.#pending = 0;
          if (abnormal) this.#emit("error", { message: reason });
          this.#emit("close", { code, reason, wasClean: !abnormal });
        }
        #fail() {
          if (this.#state === states.CLOSED) return;
          if (this.#id && !this.#closing) this.#release(1000, "").catch(() => {});
          this.#finish(1006, "WebSocket request failed", true);
        }
        async #release(code, reason) {
          this.#closing = true;
          return socketRequest({ op: "close", socketID: this.#id, code, reason });
        }
        async #connect(protocols) {
          const opened = await socketRequest({ op: "open", url: this.#url, protocols });
          if (typeof opened.socketID !== "string" || !opened.socketID) throw new Error("Missing socket ID");
          this.#id = opened.socketID;
          if (this.#state !== states.CONNECTING) {
            await this.#release(1000, "");
            return;
          }
          const selected = opened.protocol ?? "";
          if (selected !== "" && !protocols.includes(selected)) throw new Error("Unexpected protocol");
          this.#protocol = selected;
          this.#state = states.OPEN;
          this.#emit("open");
          while (this.#state === states.OPEN) {
            let packet;
            try {
              packet = await socketRequest({ op: "receive", socketID: this.#id });
            } catch (error) {
              // Local close cancels a pending read. Only its own reply settles the socket.
              if (this.#closing) return;
              throw error;
            }
            if (this.#closing || this.#state === states.CLOSED) return;
            if (Number.isInteger(packet.code)) {
              this.#finish(packet.code, packet.reason ?? "", !!packet.abnormal || packet.code === 1006);
              return;
            }
            if (this.#state !== states.OPEN) return;
            let data = packet.text;
            if (typeof data !== "string") {
              if (typeof packet.base64 !== "string") throw new Error("Missing message");
              const bytes = decodeFetchBytes(packet.base64);
              data = this.binaryType === "arraybuffer" ? Uint8Array.from(bytes).buffer : bytes;
            }
            this.#emit("message", { data });
          }
        }

        send(value) {
          if (this.#state !== states.OPEN) throw new DOMException("Socket is not open", "InvalidStateError");
          let fields, size;
          if (typeof value === "string") {
            fields = { text: value };
            size = byteLength(value);
          } else {
            if (!(value instanceof ArrayBuffer || ArrayBuffer.isView(value))) throw new TypeError("Expected text or bytes");
            const bytes = ArrayBuffer.isView(value)
              ? new Uint8Array(value.buffer, value.byteOffset, value.byteLength) : new Uint8Array(value);
            fields = { base64: encodeRequestBody(bytes) };
            size = bytes.length;
          }
          if (size > 4096 || this.#pending + size > 16384) throw new RangeError("WebSocket message limit");
          this.#pending += size;
          this.#writes = this.#writes.then(async () => {
            if (this.#state === states.CLOSED) return;
            await socketRequest({ op: "send", socketID: this.#id, ...fields });
            if (this.#state !== states.CLOSED) this.#pending -= size;
          }).catch(() => this.#fail());
        }

        close(code = 1000, reason = "") {
          if (this.#state >= states.CLOSING) return;
          if (code !== 1000 && !(Number.isInteger(code) && code >= 3000 && code <= 4999))
            throw new DOMException("Invalid close code", "InvalidAccessError");
          reason = String(reason);
          if (byteLength(reason) > 123) throw new SyntaxError("Close reason too long");
          if (this.#state === states.CONNECTING) {
            this.#finish(code, reason, false);
            return;
          }
          this.#state = states.CLOSING;
          this.#writes.then(async () => {
            if (this.#state === states.CLOSED) return;
            const reply = await this.#release(code, reason);
            const result = reply?.code ?? code;
            this.#finish(result, reply?.reason ?? reason, !!reply?.abnormal || result === 1006);
          }).catch(() => this.#fail());
        }
      }
      for (const [key, value] of Object.entries(states)) {
        Object.defineProperty(WebSocket, key, { value, enumerable: true });
        Object.defineProperty(WebSocket.prototype, key, { value, enumerable: true });
      }
      return WebSocket;
    })();
    """#
}
