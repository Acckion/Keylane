/// Values and sealed-asset SQLite access shared by both command modes.
enum MacOSReviewedRaycastDataAPI {
    static let source = #"""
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

    export async function executeSQL(databasePath, query) {
      if (typeof databasePath !== "string" || !databasePath.startsWith("/assets/") || typeof query !== "string") {
        throw new TypeError("Expected a reviewed SQLite asset and a read-only SQL query");
      }
      const select = globalThis.keylane.querySQLite;
      if (typeof select !== "function") throw new Error("SQLite asset access was not granted");
      const raw = select(databasePath, query);
      if (typeof raw !== "string") throw new Error("SQLite asset query could not run");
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

    static let view = #"""
    import reviewedRuntime from "@keylane/reviewed-view";

    function fetchOptions(options) {
      if (options.body !== undefined || options.credentials === "include" ||
          options.redirect === "manual" || options.redirect === "error") throw new TypeError("Unsupported fetch options");
      const method = String(options.method ?? "GET").toUpperCase();
      if (!["GET", "HEAD"].includes(method)) throw new TypeError("Only reviewed GET and HEAD requests are available");
      const raw = options.headers ?? {};
      const entries = Array.isArray(raw) ? raw : Object.entries(raw);
      if (entries.length > 3) throw new TypeError("Unsupported HTTP headers");
      const headers = Object.create(null);
      for (const [name, value] of entries) {
        const key = String(name).toLowerCase();
        if (!["accept", "if-none-match", "if-modified-since"].includes(key) || Object.hasOwn(headers, key)) {
          throw new TypeError("Unsupported HTTP header");
        }
        headers[key] = String(value);
      }
      return { method, headers };
    }

    function decodeText(base64) {
      const text = globalThis.keylane.decodeDataText(base64);
      if (typeof text !== "string") throw new Error("Invalid response text");
      return text;
    }

    async function scopedFetch(input, options = {}, implicitSignal) {
      const url = typeof input === "string" ? input : input?.href;
      if (typeof url !== "string" || !/^https?:\/\//iu.test(url) || url.length > 2048) throw new TypeError("Expected an HTTP(S) URL");
      const value = await reviewedRuntime.requestData({ url, ...fetchOptions(options) }, [options.signal, implicitSignal]);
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
      const request = hookHTTPOptions(options);
      return useCachedPromise(async (source, init) => {
        const response = await scopedFetch(source, { ...init, signal: options.signal }, abortable.current?.signal);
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
        ...options, abortable, onWillExecute: args => options.onWillExecute?.(args.slice(0, 2)),
      });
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

    export function useStreamJSON(url, options = {}) {
      const abortable = useRef();
      const data = useRef();
      const pageSize = options.pageSize ?? 20;
      const request = hookHTTPOptions(options);
      const dataPath = options.dataPath instanceof RegExp ? [options.dataPath.source, options.dataPath.flags] : options.dataPath;
      return useCachedPromise((input, init) => async ({ page, cursor }) => {
        if (!Number.isSafeInteger(pageSize) || pageSize < 1 || pageSize > 128) throw new RangeError("Invalid JSON page size");
        if (page === 0) {
          const previous = data.current = { input, iterator: undefined, next: undefined };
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
            const response = await scopedFetch(input, { ...init, signal: options.signal }, abortable.current?.signal);
            if (!response.ok) throw new Error("HTTP " + response.status);
            root = await response.json();
          }
          if (data.current !== previous) return { data: [], hasMore: false };
          let examined = 0;
          previous.iterator = (function* () {
            for (const array of arraysAt(root, options.dataPath)) for (const row of array) {
              const transformed = options.transform ? options.transform(row) : row;
              const items = options.transform && Array.isArray(transformed) ? transformed : [transformed];
              for (const item of items) {
                if (++examined > 4096) throw new RangeError("JSON item limit");
                if (!options.filter || options.filter(item)) yield item;
              }
            }
          })();
          previous.next = previous.iterator.next();
        }
        const state = data.current;
        if (state?.input !== input || !state.next) return { data: [], hasMore: false };
        const rows = [];
        while (!state.next.done && rows.length < pageSize) {
          rows.push(state.next.value);
          state.next = state.iterator.next();
        }
        return { data: rows, cursor: (cursor ?? 0) + rows.length, hasMore: !state.next.done };
      }, [url, request, pageSize, dataPath, options.filter?.toString(), options.transform?.toString()], {
        ...options, abortable, onWillExecute: args => options.onWillExecute?.(args.slice(0, 2)),
      });
    }

    export function useSQL(databasePath, query, options = {}) {
      return { ...usePromise(executeSQL, [databasePath, query], options), permissionView: undefined };
    }
    """#
}
