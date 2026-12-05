import Foundation

// Exercise exactly the policy used by the launcher's local monitor with identity
// stand-ins. No NSWindow, Workspace launch, or input monitoring is installed.
final class WindowIdentity {}
let panel = WindowIdentity(), picker = WindowIdentity()
let other = WindowIdentity(), newPanel = WindowIdentity(), oldPicker = WindowIdentity()
var current = true
var probes = 0
func decide(_ target: WindowIdentity?, owner: Bool = true, visible: Bool = true,
            activePanel: WindowIdentity? = panel, attachedPicker: WindowIdentity? = picker) -> ExtensionFileActionClickScope.Decision {
    ExtensionFileActionClickScope.decide(target: target, panel: activePanel, attachedPicker: attachedPicker,
        extensionOwned: owner, visible: visible, authorized: { probes += 1; return current })
}
precondition(decide(panel) == .retain)
precondition(decide(picker) == .retain)
precondition(decide(other) == .retireAndPass)
precondition(decide(nil) == .retireAndPass)
precondition(decide(panel, owner: false) == .unrelated)
precondition(probes == 2, "Unrelated clicks must not check filesystem or lease")
current = false
precondition(decide(panel) == .retireAndConsume)
precondition(decide(picker) == .retireAndConsume)
current = true
precondition(decide(panel, visible: false) == .retireAndConsume)
precondition(decide(panel, activePanel: newPanel, attachedPicker: nil) == .retireAndPass)
precondition(decide(oldPicker, activePanel: newPanel, attachedPicker: nil) == .retireAndPass)
precondition(decide(picker, attachedPicker: nil) == .retireAndPass)
precondition(decide(panel, activePanel: nil, attachedPicker: nil) == .retireAndPass)
print("PASS extension file panel mouse routing: active panel and its picker, external click, revoke, close and replacement")
