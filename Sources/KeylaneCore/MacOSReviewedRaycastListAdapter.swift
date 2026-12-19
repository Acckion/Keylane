/// Projection for reviewed lists and documents. This is inserted in the same
/// renderer as Detail, reusing its handler registry and page lifetime.
enum MacOSReviewedRaycastListAdapter {
    static let source = #"""
    const component = type => ({ children, ...props }) => h(type, props, children);
    const Metadata = component("metadata");
    Metadata.Label = component("label");
    Metadata.Link = component("link");
    Metadata.Separator = component("separator");
    Metadata.TagList = component("tags");
    Metadata.TagList.Item = component("tag");
    const Detail = ({ actions, metadata, ...props }) => h("detail", props, actions, metadata);
    Detail.Metadata = Metadata;

    const List = ({ children, actions, searchBarAccessory, ...props }) =>
      h("list", props, children, actions, searchBarAccessory);
    List.Section = component("list-section");
    List.Item = ({ actions, detail, ...props }) => h("row", props, actions, detail);
    List.Item.Detail = ({ metadata, ...props }) => h("row-detail", props, metadata);
    List.Item.Detail.Metadata = Metadata;
    List.EmptyView = ({ actions, ...props }) => h("empty", props, actions);
    List.Dropdown = component("dropdown");
    List.Dropdown.Item = component("option");
    List.Dropdown.Section = component("option-section");

    const Grid = ({ children, actions, searchBarAccessory, ...props }) =>
      h("grid", props, children, actions, searchBarAccessory);
    Grid.Item = ({ content, title, actions, ...props }) => h("row", {
      ...props, title: title ?? props.id ?? "Item", gridTitle: title, gridContent: content,
    }, actions);
    Grid.Section = List.Section;
    Grid.EmptyView = List.EmptyView;
    Grid.Dropdown = List.Dropdown;
    Grid.Fit = Object.freeze({ Contain: "contain", Fill: "fill" });
    Grid.Inset = Object.freeze({ Zero: "zero", Small: "sm", Medium: "md", Large: "lg" });
    Grid.ItemSize = Object.freeze({ Small: "small", Medium: "medium", Large: "large" });
    Grid.AspectRatio = Object.freeze({ One: "1", ThreeToTwo: "3/2", TwoToThree: "2/3", FourToThree: "4/3", ThreeToFour: "3/4", SixteenToNine: "16/9", NineToSixteen: "9/16" });
    function colorVariants(value) {
      return {
        light: typeof value === "string" ? value : typeof value?.light === "string" ? value.light : undefined,
        dark: typeof value?.dark === "string" ? value.dark : undefined
      };
    }
    function gridMedia(content) {
      const value = content?.value ?? content;
      const gridTooltip = typeof content?.tooltip === "string" ? content.tooltip : undefined;
      if (typeof value === "string" && !/[/.:-]/.test(value) && value.length <= 16) return { glyph: value, gridTooltip };
      const swatch = colorVariants(value?.color);
      const art = artwork(value);
      if (art) return { icon: art, gridTooltip };
      return { color: swatch.light ?? swatch.dark, darkColor: swatch.dark, gridTooltip };
    }
    const visible = node => node.children.filter(child => !child.hidden);
    function separate(node, allowed) {
      const grouped = new Map();
      for (const child of visible(node)) {
        if (!allowed.includes(child.type) || grouped.has(child.type)) throw new Error("Invalid " + node.type + " child");
        grouped.set(child.type, child);
      }
      return grouped;
    }
    function richText(value) {
      if (value == null || typeof value === "string") return value ?? undefined;
      if (value instanceof Date && Number.isFinite(+value)) return value.toISOString();
      return typeof value.value === "string" ? value.value : undefined;
    }
    function projectAccessory({ text, tag, date, icon, tooltip }) {
      const tagValue = tag?.value ?? tag;
      const time = value => value instanceof Date && Number.isFinite(+value) ? +value : undefined;
      const light = value => typeof value === "string" ? value : typeof value?.light === "string" ? value.light : undefined;
      const dark = value => typeof value?.dark === "string" ? value.dark : undefined;
      const tagDate = time(tagValue);
      return {
        text: typeof text === "string" ? text : typeof text?.value === "string" ? text.value : undefined,
        tag: tagDate === undefined && typeof tagValue === "string" ? tagValue : undefined,
        dateMilliseconds: time(date?.value ?? date),
        tagDateMilliseconds: tagDate,
        color: light(text?.color), darkColor: dark(text?.color),
        tagColor: light(tag?.color), tagDarkColor: dark(tag?.color),
        icon: artwork(icon), tooltip
      };
    }
    function artwork(value) {
      if (!value) return undefined;
      if (typeof value === "string") return { source: value };
      if (installedApplicationPaths.has(value.fileIcon)) return { source: "app-icon:" + value.fileIcon };
      const { source, fallback, mask, tintColor } = value;
      const files = colorVariants(source ?? value);
      const tint = colorVariants(tintColor);
      const uri = files.light ?? files.dark ?? fallback;
      if (typeof uri !== "string") return undefined;
      return {
        source: uri, darkSource: files.dark,
        fallback: typeof fallback === "string" ? fallback : undefined,
        tintColor: tint.light ?? tint.dark, darkTintColor: tint.dark, mask,
      };
    }
    function metadata(node, prefix) {
      if (!node) return [];
      return visible(node).map((row, index) => {
        const { title, text, target, icon } = row.props;
        switch (row.type) {
          case "separator": return { kind: "separator" };
          case "label": {
            const value = richText(text);
            const date = text instanceof Date && Number.isFinite(+text) ? +text : undefined;
            const tint = value !== undefined && typeof text === "object" && text !== null ? text.color : undefined;
            const color = typeof tint === "string" ? tint : tint?.light;
            const darkColor = typeof tint?.dark === "string" ? tint.dark : undefined;
            return { kind: "label", title, text: value, dateMilliseconds: date,
              color: typeof color === "string" ? color : undefined, darkColor, icon: artwork(icon) };
          }
          case "link": return { kind: "link", title, text, target };
          case "tags":
            return { kind: "tags", title, tags: visible(row).map((tag, tagIndex) => {
              if (tag.type !== "tag") throw new Error("Invalid metadata tag");
              const { text, color, icon, onAction } = tag.props;
              const actionID = typeof onAction === "function" ? prefix + "-" + index + "-" + tagIndex : undefined;
              if (actionID) bind("tag:" + actionID, onAction);
              const lightColor = typeof color === "string" ? color : color?.light;
              const darkColor = typeof color?.dark === "string" ? color.dark : undefined;
              return { text: text ?? "", color: typeof lightColor === "string" ? lightColor : undefined, darkColor, icon: artwork(icon), actionID };
            }) };
          default: throw new Error("Invalid metadata row");
        }
      });
    }
    function document(node, prefix) {
      if (!node) return undefined;
      return { markdown: node.props.markdown ?? "", isLoading: node.props.isLoading,
        metadata: metadata(separate(node, node.type === "detail" ? ["panel", "metadata"] : ["metadata"]).get("metadata"), prefix) };
    }

    function filtersLocally(value, handler) {
      return typeof value === "object" && value !== null ? true : value ?? (typeof handler !== "function");
    }
    const listState = new Map();
    const dropdownStorage = grants.has("cache.write")
      ? new (require("./cache.js").Cache)({ namespace: "keylane.list-dropdown", capacity: 4096 })
      : undefined;
    function listProjection(list, pageID, depth) {
      const props = list.props;
      const grid = list.type === "grid" ? { columns: props.columns ?? ({small:8, medium:5, large:3})[props.itemSize] ?? 5,
        inset: props.inset ?? "md", fit: props.fit ?? "contain", aspectRatio: props.aspectRatio ?? 1 } : undefined;
      const local = listState.get(pageID) ?? {};
      listState.set(pageID, local);
      const rows = new Map();
      const sections = [];
      let ungrouped;
      let dropdownNode, emptyNode, panel;
      const projectRow = (row, path) => {
        if (row.type !== "row") throw new Error("Invalid list row");
        const p = row.props;
        const id = p.id ?? (row.key == null ? "row:" + path : String(row.key));
        if (rows.has(id)) throw new Error("Duplicate list ID");
        rows.set(id, row);
        const media = list.type === "grid" ? { ...gridMedia(p.gridContent), gridTitle: richText(p.gridTitle) } : {};
        return { ...(p.icon !== undefined ? { icon: artwork(p.icon) } : {}), ...media,
          id, title: richText(p.title), subtitle: richText(p.subtitle), keywords: p.keywords,
          accessories: (p.accessories ?? []).map(projectAccessory) };
      };
      for (const [index, child] of visible(list).entries()) {
        switch (child.type) {
          case "row":
            if (!ungrouped) sections.push(ungrouped = { rows: [] });
            ungrouped.rows.push(projectRow(child, String(index)));
            continue;
          case "list-section":
            sections.push({ title: list.type === "grid" ? child.props.title : (child.props.title ?? ""), subtitle: child.props.subtitle,
              grid: grid && { columns: child.props.columns ?? grid.columns, inset: child.props.inset ?? grid.inset,
                fit: child.props.fit ?? grid.fit, aspectRatio: child.props.aspectRatio ?? grid.aspectRatio },
              rows: visible(child).map((row, j) => projectRow(row, index + ":" + j)) });
            break;
          case "dropdown": if (dropdownNode) throw new Error("Duplicate dropdown"); dropdownNode = child; break;
          case "empty": if (emptyNode) throw new Error("Duplicate empty view"); emptyNode = child; break;
          case "panel": if (panel) throw new Error("Duplicate list action panel"); panel = child; break;
          default: throw new Error("Invalid list content");
        }
        ungrouped = undefined;
      }

      const request = props.selectedItemId;
      if (request !== local.requestedSelection) {
        local.selected = request;
        local.noSelection = false;
        local.requestedSelection = request;
      }
      const selected = local.noSelection ? undefined : (rows.has(local.selected) ? local.selected : rows.keys().next().value);
      if (local.reported !== selected && typeof props.onSelectionChange === "function") {
        local.reported = selected;
        afterProjection.push(() => props.onSelectionChange(selected ?? null));
      }
      const row = rows.get(selected);
      const content = row && separate(row, ["panel", "row-detail"]);
      const showsDetail = props.isShowingDetail === true;
      const activePanel = content?.get("panel") ?? (!row && emptyNode && props.isLoading !== true ? separate(emptyNode, ["panel"]).get("panel") : undefined) ?? panel;
      const filters = filtersLocally(props.filtering, props.onSearchTextChange);
      bind("listSelect", id => {
        local.selected = id;
        local.noSelection = id === undefined;
      });
      bind("listQuery", props.onSearchTextChange);
      const hasMore = props.pagination?.hasMore === true && typeof props.pagination.onLoadMore === "function";
      if (hasMore) bind("listMore", props.pagination.onLoadMore);
      let dropdown;
      if (dropdownNode) {
        const d = dropdownNode.props;
        const option = item => {
          if (item.type !== "option") throw new Error("Invalid dropdown item");
          return { value: item.props.value, title: item.props.title, keywords: item.props.keywords, icon: artwork(item.props.icon) };
        };
        const groups = [];
        let open;
        for (const child of visible(dropdownNode)) {
          if (child.type === "option-section") {
            groups.push({ title: child.props.title, options: visible(child).map(option) }); open = undefined;
          } else {
            if (!open) groups.push(open = { options: [] });
            open.options.push(option(child));
          }
        }
        const values = groups.flatMap(group => group.options.map(o => o.value));
        const storageID = d.id ?? "depth:" + depth;
        const canStore = d.storeValue === true && dropdownStorage && typeof storageID === "string" &&
          storageID.length > 0 && new TextEncoder().encode(storageID).length <= 128;
        const stored = canStore ? dropdownStorage.__keylanePeek(storageID) : undefined;
        const preferred = d.value ?? local.dropdown ?? (values.includes(stored) ? stored : d.defaultValue);
        const selectedValue = typeof preferred === "string" && new TextEncoder().encode(preferred).length <= 96
          ? preferred : values[0];
        if (d.value == null && local.dropdown == null && selectedValue !== undefined) {
          local.dropdown = selectedValue;
          afterProjection.push(() => d.onChange?.(selectedValue));
        }
        dropdown = { sections: groups,
          value: values.includes(selectedValue) ? selectedValue : undefined,
          unmatchedTitle: values.includes(selectedValue) ? undefined : selectedValue,
          tooltip: d.tooltip, placeholder: d.placeholder ?? d.searchBarPlaceholder,
          observesQuery: typeof d.onSearchTextChange === "function",
          filtering: filtersLocally(d.filtering, d.onSearchTextChange), isLoading: d.isLoading, throttle: d.throttle };
        bind("listDropdownQuery", d.onSearchTextChange);
        bind("listDropdown", value => {
          local.dropdown = value;
          if (canStore) {
            try { dropdownStorage.set(storageID, value); } catch { /* Keep the current selection if the cache is full. */ }
          }
          return d.onChange?.(value);
        });
      }
      const empty = emptyNode && { title: emptyNode.props.title, description: emptyNode.props.description,
        icon: artwork(emptyNode.props.icon) };
      return {
        activePanel, quickLookPath: row?.props.quickLook?.path,
        list: { sections, grid, selectedID: selected, requestedSelection: props.selectedItemId,
          placeholder: props.searchBarPlaceholder, searchText: props.searchText,
          filtering: filters, observesQuery: typeof props.onSearchTextChange === "function", throttle: props.throttle,
          dropdown, empty, hasMore, pageSize: props.pagination?.pageSize == null ? undefined :
            Math.min(30, Math.max(1, Math.trunc(props.pagination.pageSize))),
          showsDetail, detail: showsDetail ? document(content?.get("row-detail"), "row-tag") : undefined },
      };
    }
    """#
}
