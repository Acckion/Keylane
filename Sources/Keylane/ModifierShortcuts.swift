import AppKit
import ApplicationServices
import Carbon
import KeylaneCore

/// No persistent system key remapping. Event tap is opt-in and removed on disable/quit.
final class ModifierShortcuts {
    private static let unmodifiedEventMarker: Int64 = 0x4B4C4E455241574B

    static func postWithoutHyperRemapping(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: unmodifiedEventMarker)
        event.post(tap: .cghidEventTap)
    }

    static func isUnmodifiedSyntheticEvent(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == unmodifiedEventMarker
    }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var originalDown: CGEvent?
    private var tracker = HyperFunctionKeyTracker()
    var observePreHyperKeyboard: ((NSEvent) -> Void)?
    var resetPreHyperKeyboard: (() -> Void)?
    var remappingSuspended: () -> Bool = { false }
    var isRemapping: Bool { tap != nil && source != nil }
    private var sourceKey: CGKeyCode?
    private var hyperFlags: CGEventFlags = []
    func configure(hyper: Bool, hyperSource: HyperKeySource, includeShift: Bool) -> String? {
        stop()
        guard hyper, let key = hyperSource.keyCode else { return nil }
        guard AXIsProcessTrusted() else { return "需要辅助功能权限才能使用 Hyper Key；授权后点击重新启用。" }
        sourceKey = key
        hyperFlags = [.maskCommand, .maskControl, .maskAlternate]
        if includeShift { hyperFlags.insert(.maskShift) }
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: CGEventMask(mask), callback: { proxy, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<ModifierShortcuts>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let tap = owner.tap { CGEvent.tapEnable(tap: tap, enable: true) }; owner.resetHyper(); owner.resetPreHyperKeyboard?(); return Unmanaged.passUnretained(event) }
            if IsSecureEventInputEnabled() || owner.remappingSuspended() { owner.resetHyper(); owner.resetPreHyperKeyboard?(); return Unmanaged.passUnretained(event) }
            if ModifierShortcuts.isUnmodifiedSyntheticEvent(event) {
                return Unmanaged.passUnretained(event)
            }
            if (type == .flagsChanged || type == .keyDown), let raw = NSEvent(cgEvent: event) {
                owner.observePreHyperKeyboard?(raw)
            }
            let key = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            return owner.remap(type: type, event: event, key: key, proxy: proxy)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { stop(); return "无法启用 Hyperkey，请检查辅助功能和输入监控权限。" }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            stop()
            return "无法启动 Hyper Key 键盘监听。"
        }
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return nil
    }
    private func remap(type: CGEventType, event: CGEvent, key: CGKeyCode, proxy: CGEventTapProxy) -> Unmanaged<CGEvent>? {
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if key == sourceKey {
            switch type {
            case .keyDown:
                if originalDown != nil { return nil }
                guard !isRepeat, let down = event.copy() else { return Unmanaged.passUnretained(event) }
                originalDown = down
                // An F-key event can carry the Fn flag even on an external
                // keyboard. Count Fn as the access key only if physically held.
                tracker.beginSource(viaFn: event.flags.contains(.maskSecondaryFn)
                    && CGEventSource.keyState(.hidSystemState, key: PhysicalModifier.fn.rawValue))
                return nil
            case .keyUp:
                defer { originalDown = nil }
                switch tracker.releaseSource() {
                case .passThrough: break
                case .replay:
                    // Continue downstream at this tap, in down/up order.
                    originalDown?.tapPostEvent(proxy)
                case .suppress: return nil
                }
            default: break
            }
            return Unmanaged.passUnretained(event)
        }

        guard PhysicalModifier(rawValue: key) == nil, key != 57 else { return Unmanaged.passUnretained(event) }
        let mapping: HyperFunctionKeyTracker.Mapping?
        switch type {
        case .keyDown: mapping = tracker.keyDown(key, isRepeat: isRepeat)
        case .keyUp: mapping = tracker.keyUp(key)
        default: mapping = nil
        }
        if let mapping {
            if mapping == .hyperWithoutFn { event.flags.remove(.maskSecondaryFn) }
            event.flags.formUnion(hyperFlags)
        }
        return Unmanaged.passUnretained(event)
    }

    private func resetHyper() {
        originalDown = nil
        tracker = HyperFunctionKeyTracker()
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }; tap = nil
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }; source = nil
        resetHyper()
    }
    deinit { stop() }
}
