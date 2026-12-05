import Foundation

/// Only an extension-owned panel and its exact attached picker may retain the
/// launcher scope. Native built-in utilities and unrelated sheets never do.
enum ExtensionFileActionClickScope {
    enum Decision: Equatable { case unrelated, retain, retireAndPass, retireAndConsume }

    static func decide<Window: AnyObject>(target: Window?, panel: Window?, attachedPicker: Window?,
        extensionOwned: Bool, visible: Bool, authorized: () -> Bool) -> Decision {
        guard extensionOwned else { return .unrelated }
        let hit = target.map { $0 === panel || $0 === attachedPicker } ?? false
        guard hit else { return .retireAndPass }
        return visible && authorized() ? .retain : .retireAndConsume
    }
}
