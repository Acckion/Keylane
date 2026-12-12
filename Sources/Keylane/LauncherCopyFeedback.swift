import Foundation

/// Shared policy for explicit copy actions. Writes and popup ownership stay
/// with the caller. A failed write must never order out the Launcher.
enum LauncherCopyFeedback {
    struct Receipt {
        let id: UUID
        let visit: UUID
        let page: Int?
        let current: @Sendable () -> Bool

        func canPresent(visit activeVisit: UUID?, page activePage: Int?, revision: Int,
                        activeRevision: Int?, visible: Bool, unobstructed: Bool) -> Bool {
            visible && unobstructed && visit == activeVisit && page == activePage
                && revision == activeRevision && current()
        }
    }

    static func take(_ pending: inout Receipt?, id: UUID?, visit: UUID) -> Receipt? {
        guard let receipt = pending, receipt.id == id, receipt.visit == visit else { return nil }
        pending = nil
        return receipt
    }

    static func present(written: Bool, message: String, dismiss: () -> Void,
                        hud: (String) -> Void, failure: (String) -> Void) {
        guard written else {
            failure(message.isEmpty ? "无法写入剪贴板，请重试。" : message)
            return
        }
        dismiss()
        hud(message)
    }
}
