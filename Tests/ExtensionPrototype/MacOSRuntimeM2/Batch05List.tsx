import { useState } from "react";
import { Action, ActionPanel, Detail, Icon, Image, List, ListItem, ListSection } from "@raycast/api";
import { getFavicon, useFetch } from "@raycast/utils";

const rows = [{ id: "first", title: "Café 文稿", keywords: ["readme"] }, { id: "second", title: "第二项", keywords: ["project"] }];
const more = { id: "third", title: "More", keywords: [] };

export default function Command() {
  if (ListItem !== List.Item || ListSection !== List.Section ||
    List.Item.Detail.Metadata.TagList.Item !== Detail.Metadata.TagList.Item) throw Error("Alias mismatch");
  const [filter, setFilter] = useState("all");
  const [page, setPage] = useState(0);
  const [query, setQuery] = useState("");
  const [selected, setSelected] = useState(null);
  const [clicked, setClicked] = useState(0);
  const remote = useFetch("https://fixture.example/" + (selected ?? "initial"), { onError: () => {} });
  return <List navigationTitle="测试目录" searchBarPlaceholder="搜文稿"
    onSearchTextChange={(value) => { setQuery(value); setPage(0); }}
    searchText={query} filtering isShowingDetail
    onSelectionChange={setSelected}
    pagination={{ pageSize: 2, hasMore: !page && filter === "all", onLoadMore: () => setPage(page + 1) }}
    searchBarAccessory={<List.Dropdown value={filter} onChange={setFilter} tooltip="类型" searchBarPlaceholder="选类型">
      <List.Dropdown.Section title="分类">
        <List.Dropdown.Item value="all" title="全部" icon={Icon.Document} />
        <List.Dropdown.Item value="none" title="清空" />
      </List.Dropdown.Section>
    </List.Dropdown>}>
    <List.EmptyView title="没有文稿" description="更换查询" icon={Icon.Document}
      actions={<ActionPanel><Action title="Reset" onAction={() => { setQuery(""); setFilter("all"); setPage(0); }} /></ActionPanel>} />
    <ListSection title="第一组" subtitle="本机">
      {(filter === "none" ? [] : page ? [...rows, more] : rows).map(row =>
        <ListItem key={row.id} title={row.title} subtitle={row.id} keywords={row.keywords}
          icon={row.id === "first" ? getFavicon("https://fixture.example/path", { mask: Image.Mask.Circle }) : Icon.Document}
          accessories={[{ tag: { value: "已就绪", color: "#123456" }, tooltip: "Fixture" }]}
          detail={<List.Item.Detail markdown={row.id + "|" + selected + "|" + clicked + "|" + (remote.data?.value ?? "-")}
            metadata={<List.Item.Detail.Metadata>
              <List.Item.Detail.Metadata.Label title="条目" text={row.title} icon={Icon.Document} />
              <List.Item.Detail.Metadata.Separator />
              <List.Item.Detail.Metadata.TagList title="标签">
                <List.Item.Detail.Metadata.TagList.Item text="点击" color="#123456" onAction={() => setClicked(clicked + 1)} />
              </List.Item.Detail.Metadata.TagList>
              <List.Item.Detail.Metadata.Link title="网页" target="https://example.com/fixture" text="查看" />
            </List.Item.Detail.Metadata>} />}
          actions={<ActionPanel><Action.Push title={"打开 " + row.id} target={
            <Detail navigationTitle="子页面" markdown={"# " + row.id + "\n\n![测试资源](pixel.png)"}
              metadata={<Detail.Metadata><Detail.Metadata.Label title="来源" text="fixture" /></Detail.Metadata>} />
          } /></ActionPanel>} />)}
    </ListSection>
  </List>;
}
