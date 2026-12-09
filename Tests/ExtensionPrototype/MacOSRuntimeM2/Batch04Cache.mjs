import { withCache } from "@raycast/utils";

export default async ({ arguments: { mode } }) => {
  let calls = 0;
  async function load(value) { return [mode, typeof value, ++calls]; }
  const cached = withCache(load);
  const equal = (observed, expected) => {
    if (JSON.stringify(observed) !== JSON.stringify(expected)) throw new Error("Unexpected cache result");
  };
  if (mode === "denied") {
    equal(await cached(42), ["denied", "number", 1]);
    equal(await cached(42), ["denied", "number", 2]);
  } else if (mode === "write") {
    equal(await cached(42), ["write", "number", 1]);
    equal(await cached(42), ["write", "number", 1]);
    equal(await cached("42"), ["write", "string", 2]);
  } else {
    equal(await cached(42), ["write", "number", 1]);
    equal(await cached("42"), ["write", "string", 2]);
    const rejected = withCache(load, { validate: () => false });
    equal(await rejected(42), ["reopen", "number", 1]);
    const expired = withCache(load, { maxAge: 0 });
    equal(await expired(42), ["reopen", "number", 2]);
    cached.clearCache();
    equal(await cached(42), ["reopen", "number", 3]);
  }
};
