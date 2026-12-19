import Foundation

extension MacOSReviewedViewSession {
    package struct Menu: Decodable, Equatable, Sendable {
        package struct Item: Decodable, Equatable, Sendable {
            package enum Kind: String, Decodable, Sendable { case item, section, submenu, separator }
            package let kind: Kind
            package let id: String
            package let title: String?
            package let subtitle: String?
            package let tooltip: String?
            package let icon: String?
            package let iconArtwork: Artwork?
            package var iconTint: String? { iconArtwork?.tintColor }
            package var iconDarkTint: String? { iconArtwork?.darkTintColor }
            package let enabled: Bool?
            package let checked: Bool?
            package let shortcut: Detail.Action.Shortcut?
            package let children: [Item]?
            package let alternates: [Item]?

            func validate(_ ids: inout Set<String>, depth: Int) -> Bool {
                guard depth <= 3, ids.count < 80, !id.isEmpty, id.utf8.count <= 96, ids.insert(id).inserted,
                      (title?.utf8.count ?? 0) <= 256, (icon?.utf8.count ?? 0) <= 256,
                      (subtitle?.utf8.count ?? 0) <= 256, (tooltip?.utf8.count ?? 0) <= 256,
                      iconArtwork?.valid != false, shortcut?.isValid != false else { return false }
                switch kind {
                case .item:
                    guard title?.isEmpty == false, children == nil else { return false }
                    if let alternates {
                        guard alternates.count == 1, let alternative = alternates.first,
                              alternative.kind == .item, alternative.alternates == nil, alternative.shortcut == nil,
                              shortcut?.modifiers.contains("opt") != true else { return false }
                        return alternative.validate(&ids, depth: depth)
                    }
                    return true
                case .separator: return children == nil && alternates == nil && enabled != true
                case .section, .submenu:
                    return alternates == nil && children?.allSatisfy { $0.validate(&ids, depth: depth + 1) } == true && (kind != .submenu || title?.isEmpty == false)
                }
            }
        }
        package let title: String?
        package let tooltip: String?
        package let icon: String?
        package let iconArtwork: Artwork?
        package let visible: Bool
        package let items: [Item]

        var valid: Bool {
            var ids = Set<String>()
            return (title?.utf8.count ?? 0) <= 256 && (tooltip?.utf8.count ?? 0) <= 256 && (icon?.utf8.count ?? 0) <= 256
                && iconArtwork?.valid != false && (visible || items.isEmpty) && items.allSatisfy { $0.validate(&ids, depth: 0) }
        }
        func contains(_ id: String) -> Bool {
            func find(_ items: [Item]) -> Bool {
                items.contains {
                    $0.kind == .item ? ($0.id == id && $0.enabled == true) || find($0.alternates ?? []) : find($0.children ?? [])
                }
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
      function itemProps(props, id, kind) {
        const { title, subtitle, tooltip, icon, onAction, disabled, checked, shortcut } = props;
        const enabled = kind === "item" && !disabled && typeof onAction === "function";
        if (enabled) bind("menu:" + id, onAction);
        const iconArtwork = artwork(icon);
        return { id, kind, title, subtitle, tooltip, icon: iconArtwork?.source, iconArtwork,
          enabled, checked, shortcut: shortcut?.macOS ?? shortcut };
      }
      function items(parent, path, depth) {
        if (depth > 3 || parent.children.length > 80) throw new Error("Menu limit exceeded");
        return visible(parent).map((child, index) => {
          const kind = child.type.replace(/^menu-/, "");
          if (!["item", "section", "submenu", "separator"].includes(kind)) throw new Error("Unsupported menu element");
          const id = path + "-" + index;
          const descriptor = itemProps(child.props, id, kind);
          const alternate = child.props.alternate;
          if (alternate != null) {
            if (kind !== "item" || alternate.type !== MenuBarExtra.Item || alternate.props.alternate != null ||
                alternate.props.shortcut != null || descriptor.shortcut?.modifiers?.includes("opt"))
              throw new Error("Invalid alternate menu item");
            descriptor.alternates = [itemProps(alternate.props, id + "-alt", "item")];
          }
          return { ...descriptor,
            children: ["section", "submenu"].includes(kind) ? items(child, id, depth + 1) : undefined };
        });
      }
      const { title, tooltip, icon } = node.props;
      const iconArtwork = artwork(icon);
      return { visible: true, title, tooltip, icon: iconArtwork?.source, iconArtwork, items: items(node, "m", 0) };
    }
    """#
}
