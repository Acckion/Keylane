/// Values and sealed-asset SQLite access shared by both command modes.
enum MacOSReviewedRaycastDataAPI {
    #if KEYLANE_LOCAL_STORE_TEST
    static let source = MacOSReviewedRaycastScripts.source + "\n" + dataSource
    #else
    static let source = dataSource
    #endif
    private static let dataSource = #"""
    import { Icon } from "@raycast/api";

    const base64Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    function decodeData(input) {
      const padding = input.endsWith("==") ? 2 : input.endsWith("=") ? 1 : 0;
      const result = new Uint8Array((input.length / 4) * 3 - padding);
      for (let i = 0, output = 0; i < input.length; i += 4) {
        const n = (base64Alphabet.indexOf(input[i]) << 18) |
          (base64Alphabet.indexOf(input[i + 1]) << 12) |
          (Math.max(0, base64Alphabet.indexOf(input[i + 2])) << 6) |
          Math.max(0, base64Alphabet.indexOf(input[i + 3]));
        if (output < result.length) result[output++] = n >> 16;
        if (output < result.length) result[output++] = n >> 8;
        if (output < result.length) result[output++] = n;
      }
      return result;
    }

    let selectAuthorizedSQLite;
    let allowVirtualSQLite = false;
    export async function executeSQL(databasePath, query) {
      return scopedSQL(databasePath, query);
    }

    async function scopedSQL(databasePath, query, signal) {
      if (typeof databasePath !== "string" || typeof query !== "string" || !query.length ||
          new TextEncoder().encode(query).length > 4096 || query.includes("\0")) {
        throw new TypeError("Expected a database reference and a read-only SQL query");
      }
      let raw;
      if (databasePath.startsWith("/assets/")) {
        const select = globalThis.keylane.querySQLite;
        if (typeof select !== "function") throw new Error("SQLite asset access was not granted");
        raw = select(databasePath, query);
      } else if (selectAuthorizedSQLite && (/^\/selection\/[0-9a-f-]{36}$/iu.test(databasePath) || allowVirtualSQLite)) {
        raw = await selectAuthorizedSQLite(databasePath, query, signal);
      } else throw new TypeError("Choose a SQLite file in this extension first");
      if (typeof raw !== "string") throw new Error("SQLite query could not run");
      return JSON.parse(raw).map(row => Object.fromEntries(Object.entries(row).map(([name, value]) =>
        [name, value && typeof value === "object" && typeof value.$bytes === "string" ? decodeData(value.$bytes) : value])));
    }

    export function getFavicon(input, { fallback = Icon.Link, mask, size = 64 } = {}) {
      const url = typeof input === "string" ? input : input?.href;
      const matched = typeof url === "string" && /^(https?):\/\/((?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)(?::(\d+))?(?=[/?#]|$)/iu.exec(url);
      if (!matched || /[\u0000-\u0020\\]/u.test(url) || url.length > 2048
          || (matched[3] && matched[3] !== (matched[1].toLowerCase() === "https" ? "443" : "80"))) {
        return { source: fallback, fallback, mask };
      }
      const pixels = Number.isFinite(size) ? Math.max(16, Math.min(256, Math.round(size))) : 64;
      // Descriptor only. Images must use the host's reviewed HTTP transport;
      // never use an ambient image loader for this source.
      return { source: matched[1].toLowerCase() + "://" + matched[2].toLowerCase() + "/favicon.ico",
        fallback, mask, size: pixels };
    }
    """#

    static let httpPrimitives = #"""
    const httpBase64Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    const readHTTPMethods = ["GET", "HEAD", "OPTIONS"];
    const writeHTTPMethods = ["POST", "PUT", "PATCH", "DELETE"];
    const HTTPHeaders = ["accept", "accept-language", "content-type", "if-none-match", "if-modified-since",
      "if-match", "if-unmodified-since", "idempotency-key", "authorization"];
    function mayPersistHTTP(request) {
      return readHTTPMethods.includes(request.method) && !Object.hasOwn(request.headers, "authorization");
    }

    function encodeRequestBody(bytes, limit = 4096) {
      if (bytes.byteLength > limit) throw new RangeError("Byte encoding limit");
      let result = "";
      for (let i = 0; i < bytes.length; i += 3) {
        const a = bytes[i], b = bytes[i+1] ?? 0, c = bytes[i+2] ?? 0;
        result += httpBase64Alphabet[a >> 2] + httpBase64Alphabet[((a & 3) << 4) | (b >> 4)] +
          (i+1 < bytes.length ? httpBase64Alphabet[((b & 15) << 2) | (c >> 6)] : "=") +
          (i+2 < bytes.length ? httpBase64Alphabet[c & 63] : "=");
      }
      return result;
    }

    function fetchOptions(options) {
      if (options.credentials === "include" || options.redirect === "manual") throw new TypeError("Unsupported fetch options");
      const method = String(options.method ?? "GET").toUpperCase();
      if (![...readHTTPMethods, ...writeHTTPMethods].includes(method)) throw new TypeError("Unsupported HTTP method");
      const raw = options.headers ?? {};
      const entries = Array.isArray(raw) ? raw : Object.entries(raw);
      if (entries.length > 8) throw new TypeError("Too many HTTP headers");
      const headers = Object.create(null);
      for (const [name, value] of entries) {
        const key = String(name).toLowerCase();
        if (!HTTPHeaders.includes(key) || Object.hasOwn(headers, key)) throw new TypeError("Unsupported HTTP header");
        headers[key] = String(value);
      }
      let body;
      if (options.body != null) {
        if (!writeHTTPMethods.includes(method)) throw new TypeError("Unexpected body for HTTP method");
        let bytes;
        if (typeof options.body === "string") {
          if (options.body.length > 4096) throw new RangeError("HTTP request body exceeds 4 KiB");
          bytes = new TextEncoder().encode(options.body);
          if (!Object.hasOwn(headers, "content-type") && entries.length < 8) headers["content-type"] = "text/plain;charset=UTF-8";
        } else if (options.body instanceof ArrayBuffer) {
          bytes = new Uint8Array(options.body);
        } else if (ArrayBuffer.isView(options.body)) {
          bytes = new Uint8Array(options.body.buffer, options.body.byteOffset, options.body.byteLength);
        } else throw new TypeError("Unsupported HTTP body");
        body = encodeRequestBody(bytes);
      }
      return { method, headers, body, redirect: options.redirect };
    }

    """#

    static let view = #"""
    import reviewedRuntime from "@keylane/reviewed-view";

    """# + httpPrimitives + #"""

    allowVirtualSQLite = reviewedRuntime.virtualSQLiteEnabled === true;
    selectAuthorizedSQLite = async (url, statement, signal) => {
      const reply = await reviewedRuntime.requestData({ url, statement }, [signal],
        { capability: "data.sqlite.selection.read" }, "sqlite");
      return decodeText(reply.body);
    };

    function decodeText(base64) {
      const text = globalThis.keylane.decodeDataText(base64);
      if (typeof text !== "string") throw new Error("Invalid response text");
      return text;
    }

    async function scopedFetch(input, request, signals) {
      const url = typeof input === "string" ? input : input?.href;
      if (typeof url !== "string" || !/^https?:\/\//iu.test(url) || url.length > 2048) throw new TypeError("Expected an HTTP(S) URL");
      const value = await reviewedRuntime.requestData({ url, ...request }, signals);
      const headers = Object.freeze({
        get(name) { const key = String(name).toLowerCase(); return Object.hasOwn(value.headers, key) ? value.headers[key] : null; },
        has(name) { return Object.hasOwn(value.headers, String(name).toLowerCase()); },
      });
      return Object.freeze({
        url: value.url, status: value.status, ok: value.status >= 200 && value.status < 300, headers,
        async text() { return decodeText(value.body); },
        async json() { return JSON.parse(decodeText(value.body)); },
        async bytes() { return decodeData(value.body); },
        async arrayBuffer() { return decodeData(value.body).buffer; },
      });
    }

    function hookHTTPOptions(options) {
      return fetchOptions(options);
    }

    export function useFetch(url, options = {}) {
      const abortable = useRef();
      // A disabled hook may have incomplete options. Keep valid cache keys, but
      // never persist or dispatch an invalid request, even during revalidation.
      let request, validationFailure;
      try {
        request = hookHTTPOptions(options);
      } catch (failure) {
        if (options.execute !== false) throw failure;
        validationFailure = failure;
      }
      return useCachedPromise(async (source, init) => {
        if (!init) throw validationFailure;
        const response = await scopedFetch(source, init, [options.signal, abortable.current?.signal]);
        let parsed;
        if (options.parseResponse) {
          parsed = await options.parseResponse(response);
        } else {
          if (!response.ok) throw new Error("HTTP " + response.status);
          parsed = /(?:^|[+/])json(?:[;\s]|$)/iu.test(response.headers.get("content-type") ?? "")
            ? await response.json() : await response.text();
        }
        return options.mapResult ? options.mapResult(parsed).data : parsed;
      }, [url, request, options.parseResponse?.toString(), options.mapResult?.toString()], {
        ...options, abortable,
        onWillExecute: request && options.onWillExecute ? args => options.onWillExecute([args[0], {
          method: request.method, headers: request.headers, body: options.body, redirect: request.redirect, signal: options.signal,
        }]) : undefined,
      }, !!request && mayPersistHTTP(request));
    }

    function arraysAt(root, path) {
      if (path instanceof RegExp) {
        const expression = new RegExp(path.source, path.flags.replace(/[gy]/gu, ""));
        const arrays = [];
        let budget = 1024;
        function visit(value, key, depth) {
          if (--budget < 0 || depth > 16) throw new RangeError("JSON nesting limit");
          if (Array.isArray(value)) {
            if (expression.test(key)) arrays.push(value);
            return;
          }
          if (value && typeof value === "object") for (const name of Object.keys(value)) {
            visit(value[name], key === "" ? name : key + "." + name, depth + 1);
          }
        }
        visit(root, "", 0);
        return arrays;
      }
      let node = root;
      if (path !== undefined && path !== "") {
        if (typeof path !== "string" || path.length > 256) throw new TypeError("Invalid JSON dataPath");
        for (const segment of path.split(".")) {
          if (!node || typeof node !== "object" || !Object.hasOwn(node, segment)) return [];
          node = node[segment];
        }
      }
      if (!Array.isArray(node)) throw new TypeError("Expected a JSON array");
      return [node];
    }

    function streamArrayParser() {
      const whitespace = value => value === 32 || value === 9 || value === 10 || value === 13;
      const row = new Uint8Array(16 * 1024);
      let length = 0, depth = 0, count = 0, quoted = false, escaped = false;
      let started = false, ended = false, comma = false;
      return {
        append(bytes) {
          const parsed = [];
          for (const byte of bytes) {
            if (ended) {
              if (!whitespace(byte)) throw new TypeError("Unexpected JSON after array");
              continue;
            }
            if (!started) {
              if (whitespace(byte)) continue;
              if (byte !== 91) throw new TypeError("Expected a top-level JSON array");
              started = true;
              continue;
            }
            if (length === 0 && whitespace(byte)) continue;
            if (!quoted && depth === 0 && (byte === 44 || byte === 93)) {
              if (length) {
                if (++count > 4096) throw new RangeError("JSON item limit");
                parsed.push(JSON.parse(decodeText(encodeRequestBody(row.subarray(0, length), row.length))));
              } else if (byte === 44 || comma) throw new TypeError("Missing JSON array item");
              length = 0;
              comma = byte === 44;
              ended = byte === 93;
              continue;
            }
            if (length === row.length) throw new RangeError("JSON item exceeds 16 KiB");
            row[length++] = byte;
            if (quoted) {
              if (escaped) escaped = false;
              else if (byte === 92) escaped = true;
              else if (byte === 34) quoted = false;
            } else if (byte === 34) quoted = true;
            else if (byte === 91 || byte === 123) {
              if (++depth > 32) throw new RangeError("JSON nesting limit");
            } else if (byte === 93 || byte === 125) {
              if (--depth < 0) throw new TypeError("Unbalanced JSON");
            }
          }
          return parsed;
        },
        finish() { if (!ended) throw new TypeError("Truncated JSON array"); },
      };
    }

    async function openArrayRequest(input, request, signal, currentSignal) {
      const url = typeof input === "string" ? input : input?.href;
      if (typeof url !== "string" || !/^https?:\/\//iu.test(url) || url.length > 2048) throw new TypeError("Expected an HTTP(S) URL");
      const opened = await reviewedRuntime.requestData({ url, ...request }, [signal, currentSignal()], undefined, "streamOpen");
      const id = Number(opened.url.split(":")[1]);
      if (!Number.isInteger(id) || id < 1) throw new Error("Invalid stream handle");
      let closed = false;
      const active = signal ? [signal] : [];
      function close() {
        if (closed) return;
        closed = true;
        active.forEach(signal => signal.removeEventListener("abort", close));
        reviewedRuntime.closeDataStream(id);
      }
      const parser = streamArrayParser();
      const readBatch = async () => {
        if (closed) return null;
        const value = await reviewedRuntime.requestData({ stream: id }, [signal, currentSignal()], undefined, "streamRead");
        if (value.status === 204) {
          parser.finish();
          return null;
        }
        return parser.append(decodeData(value.body));
      };
      active.forEach(signal => signal.addEventListener("abort", close, { once: true }));
      if (active.some(signal => signal.aborted)) close();
      return { readBatch, close };
    }

    export function useStreamJSON(url, options = {}) {
      const abortable = useRef();
      const data = useRef();
      const pageSize = options.pageSize ?? 20;
      const request = hookHTTPOptions(options);
      const incrementally = request.method === "GET" && !options.dataPath &&
        (typeof url === "string" ? /^https?:\/\//iu.test(url) : /^https?:\/\//iu.test(url?.href ?? ""));
      useEffect(() => () => data.current?.close?.(), []);
      useEffect(() => { if (options.execute === false) data.current?.close?.(); }, [options.execute]);
      const dataPath = options.dataPath instanceof RegExp ? [options.dataPath.source, options.dataPath.flags] : options.dataPath;
      return useCachedPromise((input, init) => async ({ page, cursor }) => {
        if (!Number.isSafeInteger(pageSize) || pageSize < 1 || pageSize > 128) throw new RangeError("Invalid JSON page size");
        if (page === 0) {
          data.current?.close?.();
          const previous = data.current = { input, buffer: [], finished: false, examined: 0 };
          if (incrementally) {
            const opened = await openArrayRequest(input, init, options.signal, () => abortable.current?.signal);
            if (data.current !== previous) { opened.close(); return { data: [], hasMore: false }; }
            previous.close = opened.close;
            previous.readBatch = opened.readBatch;
          } else {
            let root;
            if (typeof input === "string" && input.startsWith("file:///assets/")) {
              const path = decodeURIComponent(input.slice("file://".length));
              const read = globalThis.keylane.readAsset;
              const raw = typeof read === "function" ? read(path, true) : undefined;
              if (typeof raw !== "string" || new TextEncoder().encode(raw).length > 64 * 1024) {
                throw new Error("JSON asset is missing, too large, or outside its scope");
              }
              root = JSON.parse(raw);
            } else {
              const response = await scopedFetch(input, init, [options.signal, abortable.current?.signal]);
              if (!response.ok) throw new Error("HTTP " + response.status);
              root = await response.json();
            }
            let batch = arraysAt(root, options.dataPath).flat();
            previous.readBatch = () => { const result = batch; batch = null; return result; };
          }
          if (data.current !== previous) return { data: [], hasMore: false };
        }
        const state = data.current;
        if (state?.input !== input || !state.readBatch) return { data: [], hasMore: false };
        try {
          while (!state.finished && state.buffer.length <= pageSize) {
            const batch = await state.readBatch();
            if (data.current !== state) { state.close?.(); return { data: [], hasMore: false }; }
            if (batch == null) { state.finished = true; state.close?.(); break; }
            for (const row of batch) {
              const transformed = options.transform ? options.transform(row) : row;
              const items = options.transform && Array.isArray(transformed) ? transformed : [transformed];
              for (const item of items) {
                if (++state.examined > 4096) throw new RangeError("JSON item limit");
                if (!options.filter || options.filter(item)) state.buffer.push(item);
              }
            }
          }
        } catch (error) { state.close?.(); throw error; }
        const rows = state.buffer.splice(0, pageSize);
        return { data: rows, cursor: (cursor ?? 0) + rows.length, hasMore: !state.finished || state.buffer.length > 0 };
      }, [url, request, pageSize, dataPath, options.filter?.toString(), options.transform?.toString()], {
        ...options, abortable, onWillExecute: args => options.onWillExecute?.(args.slice(0, 2)),
      }, !incrementally && mayPersistHTTP(request));
    }

    export function useSQL(databasePath, query, options = {}) {
      const abortable = useRef();
      return { ...usePromise((path, statement) => scopedSQL(path, statement, abortable.current?.signal),
        [databasePath, query], { ...options, abortable }), permissionView: undefined };
    }
    """#
}

/// Shared script request encoding. No host executor is installed.
enum MacOSReviewedRaycastScripts {
    static let source = #"""
    // Private dependency injection only. The executor owns deadline enforcement
    // and cancellation. Never consult an extension-controlled global or spawn.
    function makeAppleScriptRunner(execute) {
      return async function runAppleScript(script, argsOrOptions, options) {
        const hasArgs = Array.isArray(argsOrOptions);
        const { language = "AppleScript", humanReadableOutput = true, timeout = 10000, signal } =
          (hasArgs ? options : argsOrOptions) ?? {};
        if (typeof script !== "string" || !["AppleScript", "JavaScript"].includes(language) ||
            typeof humanReadableOutput !== "boolean" || !Number.isSafeInteger(timeout) || timeout < 0)
          throw new TypeError("Invalid AppleScript request");
        const args = humanReadableOutput ? [] : ["-ss"];
        if (language === "JavaScript") args.push("-l", language);
        if (hasArgs) {
          args.push("-");
          for (const arg of argsOrOptions) {
            if (typeof arg !== "string" || arg.includes("\0")) throw new TypeError("Invalid AppleScript argument");
            args.push(arg);
          }
        }
        if (signal?.aborted) throw signal.reason ?? Object.assign(new Error("Aborted"), { name: "AbortError" });
        if (!execute) throw Object.assign(new Error("AppleScript execution is unavailable in this runtime"), { code: "EACCES" });
        const stdin = new TextEncoder().encode(script);
        const { stdout, stderr, exitCode, signal: termination = null, timedOut = false, error } =
          await execute({ args, stdin, timeout, signal });
        if (error || timedOut || termination !== null || exitCode !== 0) {
          const message = timedOut ? "AppleScript timed out after " + timeout + " milliseconds" :
            error?.message || "AppleScript execution failed";
          throw Object.assign(new Error(message), {
            cause: error, code: timedOut ? "ETIMEDOUT" : error?.code,
            stdout, stderr, exitCode, signal: termination, timedOut
          });
        }
        if (typeof stdout !== "string") throw new TypeError("Invalid AppleScript output");
        return stdout.replace(/\r?\n$/, "");
      };
    }
    export const runAppleScript = makeAppleScriptRunner();
    export async function runPowerShellScript() {
      throw new Error("PowerShell is only supported on Windows");
    }
    """#
}
