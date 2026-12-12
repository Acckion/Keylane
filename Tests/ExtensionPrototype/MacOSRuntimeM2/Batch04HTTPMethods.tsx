import { Detail } from "@raycast/api";
import { useFetch } from "@raycast/utils";

export default function Command() {
  const dormant = useFetch("https://fixture.example/dormant", {
    execute: false, method: "POST", headers: { "Accept-Encoding": "gzip" },
  });
  const result = useFetch("https://fixture.example/write", {
    method: "POST", headers: { "Content-Type": "application/octet-stream" },
    body: new Uint8Array([0, 128, 255]), onError: () => {},
    parseResponse: async response => (await response.json()).value,
  });
  if (dormant.isLoading || dormant.error || dormant.data !== undefined) throw new Error("Unexpected dormant request");
  return <Detail markdown={result.error ? "write-denied" : result.data ?? "pending"} />;
}
