import AppKit
import SwiftUI
import KeylaneCore

// No window or first responder. Exercise the actual picker, field row and query frame.
let longText = String(repeating: "长查询", count: 40)
let fields = [InlineArgument(longText),
              InlineArgument(longText, choices: [.init(longText, "picked")]),
              InlineArgument(longText)]
let values = [longText, "picked", longText]
let preferred = zip(fields, values).map { $0.displayWidth($1) }
for width: CGFloat in [760, 680] {
    let header = HStack(spacing: 12) {
        Image(systemName: "magnifyingglass").frame(width: 22)
        TextField("", text: .constant(longText)).textFieldStyle(.plain).frame(width: 240)
        Image(systemName: "link").frame(width: 22)
        InlineArgumentBar(focusRequest: 0, returnToQuery: {}, fields: fields,
                          values: .constant(values), submit: {}, cancel: {})
    }.padding(.horizontal, 19)
    let size = NSHostingController(rootView: header).sizeThatFits(in: CGSize(width: width, height: 61))
    precondition(size.width <= width && size.height <= 61)
    let remaining = width - 38 - 36 - 44 - 240
    let actual = InlineArgument.widths(preferred, available: remaining)
    precondition(actual.min()! >= 90 && actual.reduce(0, +) + 14 <= remaining)
    print("PASS inline header", size, actual)
}
