/// Hooks for the real React view adapter. Asynchronous work only publishes
/// while its invocation owns this mounted hook. It does not use host polling.
enum MacOSReviewedRaycastDataHooks {
    static let source = #"""
    import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
    import { AI, LocalStorage } from "@raycast/api";
    import viewRuntime from "@keylane/reviewed-view";

    class ViewAbortSignal {
      #listeners = new Map();
      aborted = false;
      reason;
      onabort = null;
      addEventListener(type, callback) {
        if (type === "abort" && typeof callback === "function" && !this.aborted) {
          if (this.#listeners.size >= 64) throw new RangeError("Abort listener limit");
          this.#listeners.set(callback, callback);
        }
      }
      removeEventListener(type, callback) { if (type === "abort") this.#listeners.delete(callback); }
      throwIfAborted() { if (this.aborted) throw this.reason; }
      abort(reason) {
        if (this.aborted) return;
        this.aborted = true;
        this.reason = reason ?? Object.assign(new Error("Operation aborted"), { name: "AbortError" });
        const callbacks = [...this.#listeners.values(), this.onabort];
        this.#listeners.clear();
        const event = Object.freeze({ type: "abort", target: this });
        for (const listener of callbacks) {
          try { listener?.call(this, event); } catch { /* Do not prevent retirement. */ }
        }
      }
    }
    class ViewAbortController {
      signal = new ViewAbortSignal();
      abort(reason) { this.signal.abort(reason); }
    }

    // Only an explicit action schedules an operation. A render, navigation or
    // argument change can retire the operation without starting another one.
    function useManualViewRequest(input, available, isAction, perform) {
      const config = useRef();
      config.current = { available, isAction, perform };
      const current = useRef();
      const [result, setResult] = useState();
      useLayoutEffect(() => {
        const mounted = { input, controller: undefined };
        current.current = mounted;
        return () => {
          if (current.current === mounted) current.current = undefined;
          mounted.controller?.abort();
        };
      }, [input]);

      const revalidate = useCallback(async () => {
        const mounted = current.current;
        const live = config.current;
        if (!input.enabled || !input.supported || !live.available() ||
            mounted?.input !== input || mounted.controller || !live.isAction(input.page)) return;
        const controller = new ViewAbortController();
        mounted.controller = controller;
        const owns = () => current.current === mounted && mounted.controller === controller;
        setResult({ input, isLoading: true });
        try {
          const data = await live.perform(input, controller.signal);
          if (owns()) setResult({ input, data, isLoading: false });
        } catch (error) {
          if (owns()) setResult({ input, error: error?.name === "AbortError" ? undefined : error, isLoading: false });
        } finally {
          if (owns()) mounted.controller = undefined;
        }
      }, [input]);
      const visible = input.enabled && result?.input === input ? result : undefined;
      return { data: visible?.data, error: visible?.error, isLoading: visible?.isLoading === true, revalidate };
    }

    export function useAI(prompt, options = {}) {
      const page = viewRuntime.useAIPage();
      const enabled = options?.execute === true;
      const supported = options != null && typeof options === "object" && !Array.isArray(options)
        && Object.keys(options).every(key => key === "execute" || key === "stream")
        && (options.stream === undefined || options.stream === false)
        && (options.execute === undefined || typeof options.execute === "boolean");
      const input = useMemo(() => ({ prompt, enabled, supported, page }), [prompt, enabled, supported, page]);
      const result = useManualViewRequest(input, viewRuntime.isAIAvailable, viewRuntime.isAIAction,
        (request, signal) => AI.ask(request.prompt, { signal }));
      const error = !supported ? new Error("Only manual non-streaming useAI is supported") :
        enabled && !viewRuntime.isAIAvailable() ? new Error("Reviewed AI bridge unavailable") : result.error;
      return { ...result, error };
    }

    export function useExec() {
      const error = new Error("useExec is unavailable in Keylane's isolated extension runtime");
      return { data: undefined, error, isLoading: false, revalidate: () => {}, mutate: async () => { throw error; } };
    }

    function useOperation(fn, args, options, cache) {
      if (typeof fn !== "function" || !Array.isArray(args)) throw new TypeError("Invalid usePromise");
      const signature = argumentSignature(args);
      const inputRef = useRef();
      const previous = inputRef.current;
      const sameArgs = signature !== undefined ? previous?.signature === signature :
        previous?.signature === undefined && previous?.args.length === args.length
          && args.every((arg, index) => Object.is(arg, previous.args[index]));
      if (!sameArgs) inputRef.current = { signature, args: [...args] };
      const input = inputRef.current;
      const active = options.execute !== false;
      const config = useRef();
      config.current = { options, cache };
      const current = useRef({ generation: 0, controller: undefined, mounted: undefined });
      const [result, setResult] = useState();
      const latest = useRef();
      function replace(next) {
        latest.current = next;
        setResult(next);
      }

      const visible = result?.input === input ? result : undefined;
      function seed() {
        const cached = cache?.read() ?? missing;
        if (cached !== missing) return cached.value;
        if (options.keepPreviousData && latest.current !== undefined) return latest.current.data;
        return options.initialData;
      }
      const data = visible ? visible.data : seed();

      function retire() {
        ++current.current.generation;
        current.current.controller?.abort();
        current.current.controller = undefined;
      }
      const liveInput = () => inputRef.current === input && current.current.mounted === input;
      const stillCurrent = generation => liveInput() && current.current.generation === generation;

      async function run(previousPage) {
        if (!liveInput()) return;
        retire();
        const generation = current.current.generation;
        const { options: live, cache: liveCache } = config.current;
        const controller = live.abortable ? new ViewAbortController() : undefined;
        current.current.controller = controller;
        if (live.abortable) live.abortable.current = controller;
        const data = latest.current?.input === input ? latest.current.data : seed();
        replace({ input, data, loading: true });
        try {
          live.onWillExecute?.(input.args);
          const position = previousPage ? {
            page: previousPage.page + 1, cursor: previousPage.cursor, lastItem: previousPage.lastItem,
          } : { page: 0 };
          let response = fn(...input.args);
          const paginated = typeof response === "function";
          if (paginated) response = response(position);
          response = await response;
          if (!stillCurrent(generation)) return;
          let output = response, page;
          if (paginated) {
            if (!Array.isArray(response?.data) || typeof response.hasMore !== "boolean") throw new TypeError("Invalid page");
            page = { ...position, cursor: response.cursor, lastItem: response.data.at(-1), hasMore: response.hasMore,
              pageSize: response.data.length || previousPage?.pageSize || 50 };
            output = previousPage ? (Array.isArray(data) ? data : []).concat(response.data) : response.data;
          }
          if (!previousPage) liveCache?.write(output);
          replace({ input, data: output, page, loading: false });
          live.onData?.(paginated ? response.data : output, paginated ? position : undefined);
        } catch (cause) {
          if (!stillCurrent(generation)) return;
          const error = cause instanceof Error ? cause : new Error(String(cause));
          replace({ input, data: latest.current?.data ?? data, error, loading: false });
          if (live.onError) live.onError(error);
          else await showFailureToast(error, live.failureToastOptions);
        } finally {
          if (current.current.controller === controller && current.current.generation === generation) {
            current.current.controller = undefined;
            if (live.abortable?.current === controller && controller) live.abortable.current = undefined;
          }
        }
      }

      useEffect(() => {
        current.current.mounted = input;
        if (active) void run();
        return () => {
          if (current.current.mounted !== input) return;
          current.current.mounted = undefined;
          retire();
        };
      }, [input, active]);

      const revalidate = () => run();
      async function mutate(update, settings = {}) {
        if (!liveInput()) return;
        const before = latest.current?.input === input ? latest.current.data : data;
        const generation = current.current.generation;
        let mutation = generation;
        let original = before;
        try {
          if (settings.optimisticUpdate) {
            retire();
            mutation = current.current.generation;
            if (before && typeof before === "object") {
              try { original = JSON.parse(JSON.stringify(before)); } catch { /* Keep non-JSON values. */ }
            }
            const optimistic = settings.optimisticUpdate(before);
            config.current.cache?.write(optimistic);
            replace({ input, data: optimistic, loading: false });
          }
          return await update;
        } catch (error) {
          if (stillCurrent(mutation) && settings.rollbackOnError !== false &&
              (settings.optimisticUpdate || typeof settings.rollbackOnError === "function")) {
            const restored = typeof settings.rollbackOnError === "function"
              ? settings.rollbackOnError(latest.current?.data) : original;
            config.current.cache?.write(restored);
            replace({ input, data: restored, loading: false });
          }
          throw error;
        } finally {
          if (stillCurrent(mutation) && settings.shouldRevalidateAfter !== false) await run();
        }
      }
      return {
        data, error: visible?.error, isLoading: visible?.loading ?? active, revalidate, mutate,
        pagination: active && visible?.page ? {
          hasMore: visible.page.hasMore,
          pageSize: visible.page.pageSize,
          onLoadMore() {
            const status = latest.current;
            if (status?.input === input && !status.loading && status.page?.hasMore) return run(status.page);
          },
        } : undefined,
      };
    }

    export function usePromise(fn, args = [], options = {}) {
      return useOperation(fn, args, options);
    }

    export function useCachedPromise(fn, args = [], options = {}, persist = true) {
      const source = Function.prototype.toString.call(fn);
      const signature = argumentSignature(args);
      const cache = cacheNamespace("promise", source);
      const key = signature === undefined ? undefined : lookupHash(signature);
      return useOperation(fn, args, options, persist ? {
        read() {
          const cached = key === undefined ? missing : readCache(cache, key);
          return cached !== missing && cached?.source === source && cached?.signature === signature ? cached : missing;
        },
        write(value) {
          if (key !== undefined) remember(cache, key, { source, signature, value });
        },
      } : undefined);
    }

    export function useCachedState(key, initialState, { cacheNamespace: namespace = "" } = {}) {
      if (typeof key !== "string" || typeof namespace !== "string") throw new TypeError("Invalid cached state key");
      const identity = JSON.stringify([namespace, key]);
      const { cache, index, legacy } = useMemo(() => {
        const old = cacheNamespace("state", namespace);
        const hash = lookupHash(identity);
        // Preserve pre-existing envelopes and keys that cannot fit the public wire format.
        const existing = readCache(old, hash);
        if (existing !== missing && existing?.identity === identity) {
          return { cache: old, index: hash, legacy: true };
        }
        if (!Cache.__keylaneSupportsName(namespace) || !Cache.__keylaneSupportsName(key)) {
          return { cache: old, index: hash, legacy: true };
        }
        return { cache: new Cache({ namespace }), index: key, legacy: false };
      }, [namespace, key]);
      const [, refresh] = useState(0);
      useEffect(() => {
        try { return cache.subscribe(changed => { if (changed === undefined || changed === index) refresh(n => n + 1); }); }
        catch { return undefined; }
      }, [cache, index]);
      let text;
      try { text = cache.__keylanePeek(index); } catch { /* Cache may be ungranted. */ }
      const decode = saved => {
        if (saved === missing) return initialState;
        if (!legacy) return saved;
        return saved?.identity === identity ? saved.value : initialState;
      };
      const value = useMemo(() => {
        if (text === undefined) return initialState;
        try { return decode(JSON.parse(text)); } catch { return initialState; }
      }, [identity, legacy, text, initialState]);
      return [value, next => {
        const result = typeof next === "function" ? next(decode(readCache(cache, index))) : next;
        if (legacy) remember(cache, index, { identity, value: result }, false);
        else if (result === undefined) cache.remove(index);
        else remember(cache, index, result, false);
      }];
    }

    export function useLocalStorage(key, initialValue) {
      const state = usePromise(async name => {
        const encoded = await LocalStorage.getItem(name);
        return encoded === undefined ? initialValue : JSON.parse(encoded).value;
      }, [key], { initialData: initialValue });
      return {
        value: state.data, isLoading: state.isLoading,
        setValue(next) { return state.mutate(LocalStorage.setItem(key, cacheValue(next)), { optimisticUpdate: () => next }); },
        removeValue() { return state.mutate(LocalStorage.removeItem(key), { optimisticUpdate: () => initialValue }); },
      };
    }

    const rankingHalfLife = 10 * 86400000;
    export function useFrecencySorting(data = [], { namespace = "", key = item => item.id, sortUnvisited } = {}) {
      const [history, set] = useCachedState("visits", { visits: [] }, { cacheNamespace: "frecency:" + namespace });
      const identify = item => {
        const id = key(item);
        if (typeof id !== "string" || id.length > 256) throw new TypeError("Invalid frecency key");
        return id;
      };
      const visits = new Map(history.visits);
      const sorted = data.map(item => ({ item, rank: visits.get(identify(item)) })).sort((a, b) => {
        if (a.rank === undefined && b.rank === undefined) return sortUnvisited?.(a.item, b.item) ?? 0;
        if (a.rank === undefined) return 1;
        if (b.rank === undefined) return -1;
        return b.rank - a.rank;
      }).map(({ item }) => item);
      const update = change => set(({ visits }) => {
        const next = new Map(visits);
        change(next);
        return { visits: Array.from(next).sort((a, b) => b[1] - a[1]).slice(0, 32) };
      });
      return {
        data: sorted,
        async visitItem(item) {
          const id = identify(item);
          const now = Date.now();
          update(next => {
            const previous = next.get(id);
            const score = previous === undefined ? 0 : 2 ** Math.min(32, (previous - now) / rankingHalfLife);
            next.set(id, now + rankingHalfLife * Math.log2(score + 100));
          });
        },
        async resetRanking(item) {
          const id = identify(item);
          update(next => next.delete(id));
        },
      };
    }
    """#
}
