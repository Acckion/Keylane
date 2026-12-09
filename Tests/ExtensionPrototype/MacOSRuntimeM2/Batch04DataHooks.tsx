import { useRef, useState } from "react";
import { Action, ActionPanel, Detail } from "@raycast/api";
import { useCachedPromise, useCachedState, useFrecencySorting, useLocalStorage, usePromise, withCache } from "@raycast/utils";

const pending = new Map();
let aborted = 0;
const pages = [1, 2];
const safeLocalError = () => {};
let cacheCalls = 0;
const memoized = withCache(async function compute(value) { return value + ":" + ++cacheCalls; });

export default function Command() {
  const [query, setQuery] = useState("old");
  const [memo, setMemo] = useState("-");
  const [denials, setDenials] = useState(0);
  const abortable = useRef();
  const q = usePromise(name => new Promise(resolve => {
    pending.set(name, resolve);
    abortable.current.signal.addEventListener("abort", () => { aborted++; });
  }), [query], { abortable });
  const paged = usePromise(() => async ({ page }) => ({
    data: [pages[page]], hasMore: page === 0, cursor: "cursor",
  }), []);
  const cached = useCachedPromise(async function loadCached() { return "warm"; }, [], { initialData: "-", execute: false });
  const local = useLocalStorage("local", 0);
  const [count, setCount] = useCachedState("shared", 0);
  const [other] = useCachedState("shared", 0);
  const ranking = useFrecencySorting(["a", "b"], { key: row => row });

  return <Detail markdown={[
    query, q.data ?? "-", String(aborted), paged.data?.join("") ?? "-", cached.data ?? "-",
    count, other, local.value ?? "-", ranking.data.join(""), memo, denials,
  ].join("|")} actions={<ActionPanel>
    <Action title="Switch" onAction={() => setQuery("new")} />
    <Action title="Resolve old" onAction={() => pending.get("old")("stale")} />
    <Action title="Resolve new" onAction={() => pending.get("new")("latest")} />
    <Action title="Advance" onAction={() => paged.pagination.onLoadMore()} />
    <Action title="Warm" onAction={() => cached.revalidate()} />
    <Action title="Store" onAction={async () => {
      let denied = 0;
      try { setCount(previous => previous + 1); } catch { denied++; }
      try { await local.setValue(8); } catch { denied++; }
      try { await ranking.visitItem("b"); } catch { denied++; }
      setDenials(denied);
    }} />
    <Action title="Use cache" onAction={async () => {
      const a = await memoized("v");
      const b = await memoized("v");
      setMemo(a + "," + b);
    }} />
    <Action title="Rollback" onAction={async () => {
      try {
        await q.mutate(Promise.reject(Error("fixture")), {
          optimisticUpdate: () => "optimistic", shouldRevalidateAfter: false,
        });
      } catch { safeLocalError(); }
    }} />
  </ActionPanel>} />;
}
