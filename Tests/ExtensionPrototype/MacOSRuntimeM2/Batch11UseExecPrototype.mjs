// First-party fixture only. The operation receives text and returns synthetic
// output in memory. This module is not part of the extension bundle.
export function makeUseExecPrototype({ useManualViewRequest, useMemo, page, isAction, authorization, fixture }) {
  const validOptions = options => options != null && typeof options === "object" && !Array.isArray(options)
    && Object.keys(options).every(key => key === "execute" || key === "parseOutput")
    && (options.execute === undefined || typeof options.execute === "boolean")
    && (options.parseOutput === undefined || typeof options.parseOutput === "function");
  const aborted = () => Object.assign(new Error("Fixture request retired"), { name: "AbortError" });

  return function useExec(file, args, options = {}) {
    const view = page();
    const permit = authorization();
    const enabled = options?.execute === true;
    const supported = file === "fixture-text" && Array.isArray(args) && args.length === 1
      && typeof args[0] === "string" && args[0].length <= 128 && !args[0].includes("\0")
      && validOptions(options);
    const text = supported ? args[0] : undefined;
    const input = useMemo(() => ({ text, enabled, supported, page: view, permit }),
      [text, enabled, supported, view, permit]);
    const result = useManualViewRequest(input,
      () => permit != null && authorization() === permit,
      isAction,
      async (request, signal) => {
        const output = await fixture(request.text, signal);
        signal.throwIfAborted();
        if (authorization() !== request.permit) throw aborted();
        if (!output || typeof output.stdout !== "string" || typeof output.stderr !== "string"
            || output.stdout.length + output.stderr.length > 4096) throw new Error("Invalid fixture output");
        if (output.timedOut) throw new Error("Fixture timed out");
        if (output.exitCode !== 0) throw new Error("Fixture failed");
        const data = options.parseOutput ? await options.parseOutput({
          stdout: output.stdout, stderr: output.stderr, exitCode: output.exitCode,
          signal: null, timedOut: false, command: "fixture-text"
        }) : output.stdout;
        signal.throwIfAborted();
        if (authorization() !== request.permit) throw aborted();
        return data;
      });
    if (!supported || permit == null) {
      return { ...result, data: undefined, isLoading: false,
        error: new Error(!supported ? "Unsupported fixture request" : "Fixture unavailable") };
    }
    return result;
  };
}
