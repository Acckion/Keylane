import JavaScriptCore

/// UTF-8-only Web TextDecoder for isolated extension contexts.
func installRuntimeTextDecoder(in context: JSContext) {
    context.evaluateScript(#"""
    if (typeof globalThis.TextDecoder === 'undefined') {
      globalThis.TextDecoder = class TextDecoder {
        #fatal; #ignoreBOM; #needed = 0; #seen = 0; #code = 0; #lower = 0x80; #upper = 0xbf; #bomSeen = false;
        constructor(label = 'utf-8', options = {}) {
          const name = String(label).replace(/^[\t\n\f\r ]+|[\t\n\f\r ]+$/g, '').toLowerCase();
          if (name !== 'utf-8' && name !== 'utf8' && name !== 'unicode-1-1-utf-8') throw new RangeError('Unsupported encoding');
          if (options === null) options = {};
          this.#fatal = !!options.fatal; this.#ignoreBOM = !!options.ignoreBOM;
        }
        get encoding() { return 'utf-8'; }
        get fatal() { return this.#fatal; }
        get ignoreBOM() { return this.#ignoreBOM; }
        #reset() { this.#needed = 0; this.#seen = 0; this.#code = 0; this.#lower = 0x80; this.#upper = 0xbf; }
        decode(input = undefined, options = {}) {
          let bytes;
          if (input === undefined) bytes = new Uint8Array(0);
          else if (input instanceof ArrayBuffer) bytes = new Uint8Array(input);
          else if (ArrayBuffer.isView(input)) bytes = new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
          else throw new TypeError('Expected an ArrayBuffer or view');
          if (options === null) options = {};
          const streaming = !!options.stream;
          let output = '';
          const emit = code => {
            if (!this.#bomSeen) { this.#bomSeen = true; if (!this.#ignoreBOM && code === 0xfeff) return; }
            output += String.fromCodePoint(code);
          };
          const invalid = () => { this.#reset(); if (this.#fatal) { this.#bomSeen = false; throw new TypeError('Invalid UTF-8'); } emit(0xfffd); };
          for (let i = 0; i < bytes.length; i++) {
            const byte = bytes[i];
            if (!this.#needed) {
              if (byte <= 0x7f) emit(byte);
              else if (byte >= 0xc2 && byte <= 0xdf) { this.#needed = 1; this.#code = byte & 0x1f; }
              else if (byte >= 0xe0 && byte <= 0xef) { this.#needed = 2; this.#code = byte & 0x0f; if (byte === 0xe0) this.#lower = 0xa0; if (byte === 0xed) this.#upper = 0x9f; }
              else if (byte >= 0xf0 && byte <= 0xf4) { this.#needed = 3; this.#code = byte & 7; if (byte === 0xf0) this.#lower = 0x90; if (byte === 0xf4) this.#upper = 0x8f; }
              else invalid();
            } else if (byte < this.#lower || byte > this.#upper) { invalid(); i--; }
            else {
              this.#lower = 0x80; this.#upper = 0xbf;
              this.#code = (this.#code << 6) | (byte & 0x3f);
              if (++this.#seen === this.#needed) { const code = this.#code; this.#reset(); emit(code); }
            }
          }
          if (!streaming) {
            if (this.#needed) invalid();
            this.#reset(); this.#bomSeen = false;
          }
          return output;
        }
      };
    }
    """#)
}
