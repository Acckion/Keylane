import { Action, ActionPanel, Detail } from "@raycast/api";
import { useStreamJSON } from "@raycast/utils";

export default function Command() {
  const streamed = useStreamJSON("https://fixture.example/large-array", {
    pageSize: 8,
    transform: record => record.label.startsWith("汉") ? record.sequence : -1,
    onError: () => {},
  });
  const data = streamed.data ?? [];
  return <Detail markdown={streamed.error ? "stream-denied" : (data.length ? data.join(",") : "pending")}
    actions={<ActionPanel><Action title="Next page" onAction={() => streamed.pagination?.onLoadMore()}/></ActionPanel>} />;
}
