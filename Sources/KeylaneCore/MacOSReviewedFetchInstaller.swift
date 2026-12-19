/// Shared guest-side Fetch installer. The caller supplies the reviewed requestData,
/// fetchOptions and decodeFetchBytes bindings and decides whether installation is authorized.
enum MacOSReviewedFetchInstaller {
    static let source = #"""
    function installReviewedFetch() {
      // Capture the intrinsic accessors so forged events and shadow properties cannot cancel a request.
      const abortState = Object.getOwnPropertyDescriptor(AbortSignal.prototype, "aborted").get;
      const abortReason = Object.getOwnPropertyDescriptor(AbortSignal.prototype, "reason").get;
      const addAbort = EventTarget.prototype.addEventListener;
      const removeAbort = EventTarget.prototype.removeEventListener;
      globalThis.fetch = async function fetch(input, init = {}) {
        if (init == null || typeof init !== "object") throw new TypeError("Invalid fetch options");
        if (init.credentials === "include" || init.redirect === "manual") throw new TypeError("Unsupported fetch options");
        const providedSignal = init.signal;
        const sourceSignal = providedSignal === undefined && input instanceof Request ? input.signal : providedSignal;
        const supplied = sourceSignal !== undefined && sourceSignal !== null;
        // The Request copy has a detached signal, so each fetch adds no persistent AbortSignal.any follower.
        if (supplied && abortState.call(sourceSignal)) throw abortReason.call(sourceSignal);
        const request = new Request(input, { ...init, signal: null });
        const controller = supplied ? new AbortController() : null;
        const onAbort = () => { if (abortState.call(sourceSignal)) controller.abort(abortReason.call(sourceSignal)); };
        if (supplied) addAbort.call(sourceSignal, "abort", onAbort);
        try {
          // Close the race between validation and listener registration.
          if (supplied) onAbort();
          if (controller?.signal.aborted) throw controller.signal.reason;
          const headers = Array.from(request.headers.entries());
          const bytes = request.body === null ? undefined : await request.bytes();
          if (controller?.signal.aborted) throw controller.signal.reason;
          const options = fetchOptions({ method: request.method, headers, body: bytes,
            credentials: init.credentials, redirect: init.redirect });
          const url = request.url;
          if (typeof url !== "string" || !/^https?:\/\//iu.test(url) || url.length > 2048) throw new TypeError("Expected an HTTP(S) URL");
          const reply = await requestData({ url, ...options }, [controller?.signal]);
          const body = decodeFetchBytes(reply.body);
          return new Response([204, 205, 304].includes(reply.status) || request.method === "HEAD" ? null : body,
            { status: reply.status, headers: reply.headers }, reply.url);
        } finally {
          if (supplied) removeAbort.call(sourceSignal, "abort", onAbort);
        }
      };
    }
    """#
}
