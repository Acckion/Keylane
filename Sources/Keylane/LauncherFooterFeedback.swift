import AppKit
import Combine
import SwiftUI

struct LauncherFooterFeedback: Equatable {
    struct Choices: Equatable {
        let owner: UUID
        let primary: String?
        let secondary: String?
    }

    let id = UUID()
    let message: String
    let style: ToastStyle
    var actionTitle: String? = nil
    var choices: Choices? = nil
    var label: String {
        [message, actionTitle, choices?.primary, choices?.secondary].compactMap { $0 }.joined(separator: " · ")
    }
}

final class LauncherFooterFeedbackPresenter {
    @Published private(set) var current: LauncherFooterFeedback?
    private var dismissal: DispatchWorkItem?
    private var action: (() -> Void)?
    private var reply: ((Int) -> Void)?
    private(set) var extensionOwner: UUID?

    func show(_ message: String, style: ToastStyle, in window: NSWindow,
              actionTitle: String? = nil, action: (() -> Void)? = nil, extensionOwner: UUID? = nil) {
        present(.init(message: message, style: style, actionTitle: actionTitle), in: window,
                owner: extensionOwner, action: action)
    }

    func showInteractive(_ message: String, style: ToastStyle, in window: NSWindow, owner: UUID,
                         primary: String?, secondary: String?, reply: @escaping (Int) -> Void) {
        let primary = primary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? primary : nil
        let secondary = secondary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? secondary : nil
        let titles = LauncherFooterFeedback.Choices(owner: owner, primary: primary, secondary: secondary)
        guard window.isVisible, primary != nil || secondary != nil else { reply(0); return }
        present(.init(message: message, style: style, choices: titles), in: window, owner: owner, reply: reply)
    }

    private func present(_ feedback: LauncherFooterFeedback, in window: NSWindow, owner: UUID?,
                         action: (() -> Void)? = nil, reply: ((Int) -> Void)? = nil) {
        let displaced = self.reply
        dismissal?.cancel()
        self.action = action
        self.reply = reply
        extensionOwner = owner
        current = feedback
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: feedback.label])
        let dismissal = DispatchWorkItem { [weak self] in
            guard self?.current?.id == feedback.id else { return }
            self?.clear()
        }
        self.dismissal = dismissal
        DispatchQueue.main.asyncAfter(deadline: .now() + (action == nil && reply == nil ? 3 : 8), execute: dismissal)
        displaced?(0)
    }

    func performAction(for feedback: LauncherFooterFeedback) {
        guard current?.id == feedback.id, feedback.choices == nil else { return }
        let action = action
        clear()
        action?()
    }

    func select(_ choice: Int, for feedback: LauncherFooterFeedback) {
        guard current?.id == feedback.id, let choices = feedback.choices, choices.owner == extensionOwner,
              choice == 0 || (choice == 1 && choices.primary != nil) || (choice == 2 && choices.secondary != nil)
        else { return }
        let resolve = reply
        reply = nil
        clear()
        resolve?(choice)
    }

    func endExtensionFeedback(_ owner: UUID, keepFinal: Bool) {
        guard extensionOwner == owner else { return }
        if keepFinal, let current, current.choices == nil, current.style != .neutral { extensionOwner = nil }
        else { clear() }
    }

    // An action is offered only after the extension successfully finishes with
    // its own failure feedback still on screen. A newer toast cannot inherit it.
    func offerExtensionFailureAction(_ owner: UUID, in window: NSWindow, message: String, title: String, action: @escaping () -> Void) {
        guard extensionOwner == owner, current?.choices == nil, current?.style == .failure else { return }
        show(message, style: .failure, in: window, actionTitle: title, action: action)
    }

    func clear() {
        dismissal?.cancel()
        dismissal = nil
        let displaced = reply
        reply = nil
        action = nil
        extensionOwner = nil
        current = nil
        displaced?(0)
    }
}

struct LauncherFooterFeedbackControl: View {
    let feedback: LauncherFooterFeedback
    let presenter: LauncherFooterFeedbackPresenter
    let title: String
    let fallback: () -> Void

    var body: some View {
        if let choices = feedback.choices {
            HStack(spacing: 2) {
                NativeHoverButton(title: feedback.message + " · 关闭提示", action: {
                    presenter.select(0, for: feedback)
                }) {
                    LauncherFooterFeedbackLabel(feedback: feedback)
                }
                .help(feedback.message)
                if let primary = choices.primary { choiceButton(primary, index: 1) }
                if let secondary = choices.secondary { choiceButton(secondary, index: 2) }
            }
        } else {
            NativeHoverButton(title: title, action: {
                guard presenter.current?.id == feedback.id else { return }
                if feedback.actionTitle != nil { presenter.performAction(for: feedback) }
                else { fallback() }
            }) {
                LauncherFooterFeedbackLabel(feedback: feedback)
            }
        }
    }

    private func choiceButton(_ text: String, index: Int) -> some View {
        NativeHoverButton(title: text, action: { presenter.select(index, for: feedback) }) {
            Text(text).font(.system(size: 13, weight: .medium)).lineLimit(1)
                .foregroundStyle(Color.accentColor).padding(.horizontal, 8)
        }
        .frame(width: min(108, max(44, ceil((text as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium)
        ]).width) + 18)))
        .help(text)
    }
}

struct LauncherFooterFeedbackLabel: View {
    let feedback: LauncherFooterFeedback

    private static let fontSize: CGFloat = 13
    private static let dotSize: CGFloat = 6
    private static let spacing: CGFloat = 12
    private static let trailingInset: CGFloat = 14
    private static var leadingInset: CGFloat { (VisualStyle.launcherControlDiameter - dotSize) / 2 }

    static func width(for feedback: LauncherFooterFeedback) -> CGFloat {
        feedback.choices == nil ? width(for: feedback.label) : 420
    }

    static func width(for message: String) -> CGFloat {
        let textWidth = (message as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium)
        ]).width
        return min(420, ceil(textWidth) + leadingInset + dotSize + spacing + trailingInset)
    }

    var body: some View {
        HStack(spacing: Self.spacing) {
            Circle()
                .fill(feedback.style.color)
                .frame(width: Self.dotSize, height: Self.dotSize)
            Text(feedback.choices == nil ? feedback.label : feedback.message)
                .font(.system(size: Self.fontSize, weight: .medium))
                .lineLimit(1)
        }
        .padding(.leading, Self.leadingInset)
        .padding(.trailing, Self.trailingInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension UtilityActions {
    static func copy(_ value: String, feedback: String) {
        let copied = copy(value)
        (NSApp.delegate as? Delegate)?.showLauncherFeedback(copied ? feedback : "无法复制到剪贴板",
                                                            style: copied ? .success : .failure)
    }
}
