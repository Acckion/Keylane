import { useState } from "react";
import { Action, ActionPanel, Detail } from "@raycast/api";
import { executeSQL, useSQL } from "@raycast/utils";
import runtime from "@keylane/reviewed-view";

const selection = "/selection/00000000-0000-0000-0000-000000000001";
const select = "SELECT title, bytes FROM records ORDER BY id";

export default function Command() {
  const [probe, setProbe] = useState("");
  const { data, error } = useSQL(selection, select, { onError: () => {} });
  return <Detail markdown={probe || (error ? "sqlite-denied" : data?.map(row => row.title + ":" + Array.from(row.bytes).join(",")).join("/") ?? "pending")}
    actions={<ActionPanel><Action title="Probe" onAction={async () => {
      let rejected = 0;
      for (const [source, statement] of [
        [selection, "DELETE FROM records"],
        [selection, "SELECT 1; SELECT 2"],
        ["/selection/00000000-0000-0000-0000-000000000002", select],
      ]) {
        try { await executeSQL(source, statement); } catch { rejected++; }
      }
      const json = await executeSQL(selection, `SELECT json_extract('{"value":7}', '$.value') AS value`);
      const response = await runtime.requestData({ url: selection, statement: "SELECT 7 AS value" }, [],
        { capability: "data.sqlite.selection.read" }, "sqlite");
      const result = JSON.parse(globalThis.keylane.decodeDataText(response.body));
      setProbe(rejected === 3 && json[0]?.value === 7 && response.sqlite === undefined && response.url === "sqlite" &&
        result[0]?.value === 7 ? "rows-only" : "unexpected");
    }}/></ActionPanel>} />;
}
