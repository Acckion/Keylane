import Foundation

extension MacOSReviewedViewSession {
    package struct Menu: Decodable, Equatable, Sendable {
        package struct Item: Decodable, Equatable, Sendable {
            package enum Kind: String, Decodable, Sendable { case item, section, submenu, separator }
            package let kind: Kind
            package let id: String
            package let title: String?
            package let icon: String?
            package let enabled: Bool?
            package let checked: Bool?
            package let shortcut: Detail.Action.Shortcut?
            package let children: [Item]?

            func validate(_ ids: inout Set<String>, depth: Int) -> Bool {
                guard depth <= 3, ids.count < 80, !id.isEmpty, id.utf8.count <= 96, ids.insert(id).inserted,
                      (title?.utf8.count ?? 0) <= 256, (icon?.utf8.count ?? 0) <= 256, shortcut?.isValid != false else { return false }
                switch kind {
                case .item: return title?.isEmpty == false && children == nil
                case .separator: return children == nil && enabled != true
                case .section, .submenu:
                    return children?.allSatisfy { $0.validate(&ids, depth: depth + 1) } == true && (kind != .submenu || title?.isEmpty == false)
                }
            }
        }
        package let title: String?
        package let tooltip: String?
        package let icon: String?
        package let visible: Bool
        package let items: [Item]

        var valid: Bool {
            var ids = Set<String>()
            return (title?.utf8.count ?? 0) <= 256 && (tooltip?.utf8.count ?? 0) <= 256 && (icon?.utf8.count ?? 0) <= 256
                && (visible || items.isEmpty) && items.allSatisfy { $0.validate(&ids, depth: 0) }
        }
        func contains(_ id: String) -> Bool {
            func find(_ items: [Item]) -> Bool {
                items.contains { $0.kind == .item ? $0.id == id && $0.enabled == true : find($0.children ?? []) }
            }
            return visible && find(items)
        }
    }
}

enum MacOSReviewedMenuAdapter {
    static let source = #"""
    const MenuBarExtra = component("menu");
    MenuBarExtra.Item = component("menu-item");
    MenuBarExtra.Section = component("menu-section");
    MenuBarExtra.Submenu = component("menu-submenu");
    MenuBarExtra.Separator = component("menu-separator");
    function menuProjection(node) {
      if (!node) return { visible: false, items: [] };
      function items(parent, path, depth) {
        if (depth > 3 || parent.children.length > 80) throw new Error("Menu limit exceeded");
        return visible(parent).map((child, index) => {
          const kind = child.type.replace(/^menu-/, "");
          if (!["item", "section", "submenu", "separator"].includes(kind)) throw new Error("Unsupported menu element");
          const { title, icon, onAction, disabled, checked, shortcut } = child.props;
          const id = path + "-" + index;
          const enabled = kind === "item" && !disabled && typeof onAction === "function";
          if (enabled) bind("menu:" + id, onAction);
          return { id, kind, title, icon: artwork(icon)?.source, enabled, checked, shortcut: shortcut?.macOS ?? shortcut,
            children: ["section", "submenu"].includes(kind) ? items(child, id, depth + 1) : undefined };
        });
      }
      const { title, tooltip, icon } = node.props;
      return { visible: true, title, tooltip, icon: artwork(icon)?.source, items: items(node, "m", 0) };
    }
    """#
}
