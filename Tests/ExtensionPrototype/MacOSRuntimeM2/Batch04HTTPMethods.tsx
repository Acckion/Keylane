import { Detail } from "@raycast/api";
import { useFetch } from "@raycast/utils";

export default function Command() {
  const result = useFetch("https://fixture.example/write", {
    method: "POST", headers: { "Content-Type": "application/octet-stream" },
    body: new Uint8Array([0, 128, 255]), onError: () => {},
    parseResponse: async response => (await response.json()).value,
  });
  return <Detail markdown={result.error ? "write-denied" : result.data ?? "pending"} />;
}
