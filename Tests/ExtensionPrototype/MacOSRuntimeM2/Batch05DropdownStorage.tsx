import { useState } from "react";
import { List } from "@raycast/api";

export default function Command() {
  const [filter, update] = useState("all");
  const [query, setQuery] = useState("");
  return <List searchBarAccessory={<List.Dropdown id="fixture" storeValue defaultValue="all"
    tooltip="Filter" placeholder="Type" onChange={update} onSearchTextChange={setQuery} filtering={false}>
    {(!query || query === "all") && <List.Dropdown.Item title="All" value="all" />}
    {(!query || query === "other") && <List.Dropdown.Item title="Other" value="other" />}
  </List.Dropdown>}>
    <List.Item id="record" title={filter + ":" + query} />
  </List>;
}
