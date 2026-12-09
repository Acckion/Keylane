/// Shared by the view and no-view import adapters. All persisted data uses the
/// existing per-installation Cache capability and its byte budget.
enum MacOSReviewedRaycastUtilityCache {
    static let source = #"""
    import { Cache } from "@raycast/api";

    function argumentSignature(value) {
      let budget = 256;
      const ancestors = new Set();
      function visit(item, depth) {
        if (--budget < 0 || depth > 16) throw new RangeError("Complex cache key");
        if (item === null || item === undefined) return [item === null ? "null" : "undefined"];
        if (typeof item === "string" || typeof item === "boolean") return [typeof item, item];
        if (typeof item === "number") return ["number", Object.is(item, -0) ? "-0" : String(item)];
        if (item instanceof Date) return ["date", item.toISOString()];
        if (typeof item !== "object" || ancestors.has(item)) throw new TypeError("Unsupported cache key");
        ancestors.add(item);
        try {
          if (Array.isArray(item)) return ["array", Array.from(item, value => visit(value, depth + 1))];
          if (![Object.prototype, null].includes(Object.getPrototypeOf(item))) throw new TypeError("Unsupported cache key");
          return ["object", Object.keys(item).sort().map(key => [key, visit(item[key], depth + 1)])];
        } finally {
          ancestors.delete(item);
        }
      }
      try {
        const key = JSON.stringify(visit(value, 0));
        return key.length <= 8192 ? key : undefined;
      } catch {
        return undefined;
      }
    }

    // A short lookup key, never a trust proof. Compare the full signature
    // before a hit, so a collision cannot return a different invocation.
    function lookupHash(key) {
      let hash = 2166136261;
      for (let i = 0; i < key.length; i++) hash = Math.imul(hash ^ key.charCodeAt(i), 16777619);
      return (hash >>> 0).toString(16).padStart(8, "0");
    }

    const cacheNamespace = (kind, namespace) => new Cache({ namespace: "keylane-utils:" + kind + ":" + lookupHash(namespace) });
    const cacheValue = value => JSON.stringify({ value });
    const missing = Symbol("uncached");
    function readCache(cache, key, touching = false) {
      try {
        const value = touching ? cache.get(key) : cache.__keylanePeek(key);
        return value === undefined ? missing : JSON.parse(value);
      } catch {
        return missing;
      }
    }
    function remember(cache, key, record, bestEffort = true) {
      try {
        const encoded = JSON.stringify(record, function (key, value) {
          const original = this[key];
          if (original instanceof ArrayBuffer || ArrayBuffer.isView(original)) throw new TypeError("Binary cache value");
          return value;
        });
        cache.set(key, encoded);
      } catch (error) {
        if (!bestEffort) throw error;
      }
    }

    export function withCache(fn, { maxAge, validate } = {}) {
      if (typeof fn !== "function" || (maxAge !== undefined && (!Number.isFinite(maxAge) || maxAge < 0)) ||
          (validate !== undefined && typeof validate !== "function")) throw new TypeError("Invalid withCache options");
      const source = Function.prototype.toString.call(fn);
      const cache = cacheNamespace("with-cache", source);
      let generation = 0;
      const wrapped = async function (...args) {
        const signature = argumentSignature(args);
        const key = signature === undefined ? undefined : lookupHash(signature);
        const stored = key === undefined ? missing : readCache(cache, key, true);
        if (stored !== missing && stored?.source === source && stored?.signature === signature &&
            (maxAge === undefined || Date.now() - stored.saved < maxAge) && (!validate || validate(stored.value))) {
          return stored.value;
        }
        const started = generation;
        const result = await fn.apply(this, args);
        if (started === generation && key !== undefined) remember(cache, key, { source, signature, saved: Date.now(), value: result });
        return result;
      };
      wrapped.clearCache = () => {
        generation++;
        try { cache.clear(); } catch { /* Cache may be ungranted. */ }
      };
      return wrapped;
    }
    """#
}
