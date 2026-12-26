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
      ...props, title, gridContent: content,
    }, actions);
    Grid.Section = List.Section;
    Grid.EmptyView = List.EmptyView;
    Grid.Dropdown = List.Dropdown;
    Grid.Fit = Object.freeze({ Contain: "contain", Fill: "fill" });
    Grid.Inset = Object.freeze({ Zero: "zero", Small: "sm", Medium: "md", Large: "lg" });
    Grid.ItemSize = Object.freeze({ Small: "small", Medium: "medium", Large: "large" });
    Grid.AspectRatio = Object.freeze({
      One: "1", ThreeToTwo: "3/2", TwoToThree: "2/3", FourToThree: "4/3",
      ThreeToFour: "3/4", SixteenToNine: "16/9", NineToSixteen: "9/16",
    });
    // Keep the existing numeric frame format. Only the public literals may
    // become numbers; the host still validates the value and range.
    function gridRatio(value, inherited) {
      if (value === undefined) return inherited;
      if (typeof value !== "string" || !Object.values(Grid.AspectRatio).includes(value)) return value;
      const [width, height = 1] = value.split("/");
      return width / height;
    }
    function gridMedia(content) {
      const value = content?.value ?? content;
      const gridTooltip = content?.tooltip;
      if (typeof value === "string" && !/[/.:-]/.test(value)) return { glyph: value, gridTooltip };
      const color = value?.color;
      if (typeof color === "string") return { color, gridTooltip };
      if (color?.light || color?.dark) return { color: color.light ?? color.dark, darkColor: color.dark, gridTooltip };
      return { icon: artwork(value), gridTooltip };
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
    function artwork(value) {
      if (!value) return undefined;
      if (typeof value === "string") return { source: value };
      const { source, fallback, mask, tintColor } = value;
      const uri = typeof source === "string" ? source : source?.light ?? source?.dark;
      const primary = typeof uri === "string" ? uri : fallback;
      if (typeof primary !== "string") return undefined;
      return {
        source: primary,
        darkSource: typeof source?.dark === "string" ? source.dark : undefined,
        tintColor: typeof tintColor === "string" ? tintColor : tintColor?.light,
        darkTintColor: tintColor?.dark,
        fallback: typeof fallback === "string" && fallback !== primary ? fallback : undefined,
        mask,
      };
    }
    function metadata(node, prefix) {
      if (!node) return [];
      return visible(node).map((row, index) => {
        const { title, text, target, icon } = row.props;
        switch (row.type) {
          case "separator": return { kind: "separator" };
          case "label": return { kind: "label", title, text, icon: artwork(icon) };
          case "link": return { kind: "link", title, text, target };
          case "tags":
            return { kind: "tags", title, tags: visible(row).map((tag, tagIndex) => {
              if (tag.type !== "tag") throw new Error("Invalid metadata tag");
              const { text, color, icon, onAction } = tag.props;
              const actionID = typeof onAction === "function" ? prefix + "-" + index + "-" + tagIndex : undefined;
              if (actionID) bind("tag:" + actionID, onAction);
              return { text, color, icon: artwork(icon), actionID };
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
        inset: props.inset ?? "md", fit: props.fit ?? "contain", aspectRatio: gridRatio(props.aspectRatio, 1) } : undefined;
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
        const title = richText(p.title);
        const media = grid ? gridMedia(p.gridContent) : {};
        // Older frames use the required row title as their caption. Only an
        // untitled grid item needs an explicit empty caption on the wire.
        if (grid && !title) media.gridTitle = "";
        return { ...media, id, title: grid && !title ? p.id ?? "Item" : title, subtitle: richText(p.subtitle), keywords: p.keywords,
          ...(p.icon !== undefined ? { icon: artwork(p.icon) } : {}), accessories: (p.accessories ?? []).map(a =>
            ({ text: richText(a.tag ?? a.text ?? a.date), color: a.tag?.color ?? a.text?.color,
               icon: artwork(a.icon), tooltip: a.tooltip })) };
      };
      for (const [index, child] of visible(list).entries()) {
        switch (child.type) {
          case "row":
            if (!ungrouped) sections.push(ungrouped = { rows: [] });
            ungrouped.rows.push(projectRow(child, String(index)));
            continue;
          case "list-section":
            sections.push({ title: child.props.title, subtitle: child.props.subtitle,
              grid: grid && { columns: child.props.columns ?? grid.columns, inset: child.props.inset ?? grid.inset,
                fit: child.props.fit ?? grid.fit, aspectRatio: gridRatio(child.props.aspectRatio, grid.aspectRatio) },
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
      // While loading, the host shows a progress view instead of the empty view.
      const visibleEmpty = !row && emptyNode && props.isLoading !== true;
      const activePanel = content?.get("panel") ?? (visibleEmpty ? separate(emptyNode, ["panel"]).get("panel") : undefined) ?? panel;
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
          const { value, title, keywords, icon } = item.props;
          return { value, title, keywords, icon: artwork(icon) };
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
        const preferred = d.value ?? local.dropdown ?? stored ?? d.defaultValue;
        if (d.value == null && local.dropdown == null && stored === preferred && values.includes(stored)) {
          local.dropdown = stored;
          afterProjection.push(() => d.onChange?.(stored));
        }
        dropdown = { sections: groups, value: values.includes(preferred) ? preferred : values[0],
          tooltip: d.tooltip, placeholder: d.placeholder ?? d.searchBarPlaceholder,
          observesQuery: typeof d.onSearchTextChange === "function",
          filtering: filtersLocally(d.filtering, d.onSearchTextChange), isLoading: d.isLoading };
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
