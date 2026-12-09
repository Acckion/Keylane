import { Detail } from "@raycast/api";
import { useFetch } from "@raycast/utils";

export default function Command() {
  const result = useFetch("https://fixture.example/auth", {
    headers: { Authorization: "Bearer synthetic-only.fixture" },
    onError: () => {},
    parseResponse: async response => (await response.json()).value,
  });
  return <Detail markdown={result.error ? "auth-denied" : result.data ?? "pending"} />;
}
