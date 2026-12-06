import AppKit
import SwiftUI
import QuickLookUI

enum VisualStyle {
    static let launcherTopInset: CGFloat = 62
    static let launcherBottomInset: CGFloat = 44
    static let launcherEdgeInset: CGFloat = 16
    static let sectionText: Font = .caption
}
extension View { func launcherScrollInsets(top: Bool = true, bottom: Bool = true) -> some View { self } }
final class Selection: ObservableObject { @Published var url: URL? }
struct Screen: View {
    @ObservedObject var selection: Selection
    var body: some View {
        HStack(spacing: 0) {
            Text("Synthetic File Search").frame(width: 240)
            if let url = selection.url {
                ResultDetailPane(scrollsPreview: false) { height in
                    ResultFilePreview(urls: [url]).frame(height: height)
                } information: {
                    DetailInformationSection(rows: [.init(title: "文件", value: url.lastPathComponent)])
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let urls = ["probe.klfixture", "fixture.txt", "unicode.md"].map { root.appendingPathComponent($0) }
for url in urls { try Data(String(repeating: "Keylane synthetic first search preview 中文\n", count: 500).utf8).write(to: url) }
#if KEYLANE_INLINE_PREVIEW_FIX
let binary = root.appendingPathComponent("bad.klfixture")
try Data([0,1,255,42]).write(to: binary)
let large = root.appendingPathComponent("large.klfixture")
try Data(String(repeating: "中文x", count: InlineTextPreview.byteLimit / 4).utf8).write(to: large)
precondition(!InlineTextPreview.usesSystemPreview(urls[0]))
precondition(!InlineTextPreview.usesSystemPreview(urls[1]))
precondition(InlineTextPreview.usesSystemPreview(root.appendingPathComponent("figure.pdf")))
precondition(InlineTextPreview.read(urls[0])?.text.contains("中文") == true)
precondition(InlineTextPreview.read(large)?.truncated == true)
precondition(InlineTextPreview.read(binary) == nil)
precondition(InlineTextPreview.read(urls[0], cancelled: { true }) == nil)
let utf16 = root.appendingPathComponent("utf16.txt")
try "Unicode 中文".data(using: .utf16)!.write(to: utf16)
precondition(InlineTextPreview.read(utf16)?.text == "Unicode 中文")
print("PASS plain text, undeclared extension, Unicode, bounded reads, cancellation and unknown binary fallback")
#endif
let selection = Selection()
let window = NSPanel(contentRect: NSRect(x: 48, y: 48, width: 700, height: 450), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
window.alphaValue = 0.02
let host = NSHostingView(rootView: Screen(selection: selection)); host.sizingOptions = []; window.contentView = host
window.orderFrontRegardless()
func containsQuickLook(_ view: NSView) -> Bool {
    view is QLPreviewView || view.subviews.contains(where: containsQuickLook)
}
var count = 0
var mountedQuickLook = false
let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { t in
    MainActor.assumeIsolated {
        mountedQuickLook = mountedQuickLook || containsQuickLook(host)
        if count == 160 {
            #if KEYLANE_INLINE_PREVIEW_FIX
            precondition(!mountedQuickLook, "Text must never mount the Quick Look plugin")
            #else
            precondition(mountedQuickLook, "The pre-fix fixture must actually mount Quick Look")
            #endif
            t.invalidate()
            window.orderOut(nil)
            print("PASS 160 first-selection and resize transitions")
            app.stop(nil)
            exit(0)
        }
        selection.url = count.isMultiple(of: 4) ? nil : urls[count % urls.count]
        window.setContentSize(NSSize(width: count.isMultiple(of: 2) ? 725 : 700, height: count.isMultiple(of: 3) ? 470 : 450))
        count += 1
    }
}
withExtendedLifetime((window, timer)) { app.run() }
