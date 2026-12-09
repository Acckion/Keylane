import { useState } from "react";
import { Action, ActionPanel, Detail, Image } from "@raycast/api";
import { executeSQL, getFavicon, useFetch, useSQL, useStreamJSON } from "@raycast/utils";

export default function Command() {
  const [query, setQuery] = useState("old");
  const [probe, setProbe] = useState(false);
  const [blocked, setBlocked] = useState(0);
  const icon = getFavicon("https://fixture.example/docs?secret=not-for-favicon", { mask: Image.Mask.Circle, size: 32 });
  const badIcon = getFavicon("file:///assets/private");
  if (icon.source !== "https://fixture.example/favicon.ico" || icon.size !== 32 || icon.mask !== Image.Mask.Circle ||
      badIcon.source !== badIcon.fallback) throw Error("Unexpected favicon descriptor");
  const onError = () => {};
  const net = useFetch("https://fixture.example/" + query, { onError, mapResult: data => ({ data: data.value }) });
  const binary = useFetch(icon.source, { execute: probe, onError, parseResponse: async response => {
    if (response.headers.get("Content-Type") !== "image/x-icon") throw Error("Invalid image content type");
    return Array.from(new Uint8Array(await response.arrayBuffer())).join(",");
  } });
  const source = useStreamJSON("file:///assets/rows.json", {
    dataPath: "records", pageSize: 1, filter: item => item > 0, transform: item => item.score * 2, onError,
  });
  const sql = useSQL("/assets/sample.sqlite", "SELECT title, bytes FROM records ORDER BY id", { onError });
  return <Detail markdown={[
    query, net.error ? "http-denied" : net.data ?? "-", binary.data ?? "-",
    source.error ? "asset-denied" : source.data?.join(",") ?? "-",
    sql.error ? "sql-denied" : sql.data?.map(row => row.title + ":" + Array.from(row.bytes).join(",")).join("/") ?? "-",
    blocked,
  ].join("|")} actions={<ActionPanel>
    <Action title="Switch" onAction={() => setQuery("new")} />
    <Action title="More" onAction={() => source.pagination.onLoadMore()} />
    <Action title="Probe" onAction={async () => {
      setProbe(true);
      let count = 0;
      for (const [file, statement] of [
        ["/assets/sample.sqlite", "DELETE FROM records"],
        ["/assets/sample.sqlite", "SELECT 1; SELECT 2"],
        ["/assets/sample.sqlite", "ATTACH DATABASE ':memory:' AS other"],
        ["/private/local.sqlite", "SELECT 1"],
      ]) {
        try { await executeSQL(file, statement); } catch { count++; }
      }
      setBlocked(count);
    }} />
  </ActionPanel>} />;
}
