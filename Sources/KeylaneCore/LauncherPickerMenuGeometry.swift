import Foundation

/// Form pickers prefer their trigger but can float inside the launcher when
/// neither adjacent gap is large enough. All measurements are logical points.
public enum LauncherPickerMenuGeometry {
    public static func visibleRows(in viewport: CGRect, chromeHeight: CGFloat = 66,
                                   rowHeight: CGFloat = 43, maximum: Int = 8) -> Int {
        min(maximum, max(1, Int((max(0, viewport.height) - chromeHeight) / rowHeight)))
    }

    public static func frame(trigger: CGRect, menu: CGSize, viewport: CGRect, gap: CGFloat = 6) -> CGRect {
        let width = min(max(0, menu.width), max(0, viewport.width))
        let height = min(max(0, menu.height), max(0, viewport.height))
        let below = viewport.maxY - trigger.maxY - gap
        let above = trigger.minY - gap - viewport.minY
        let preferredY: CGFloat
        if height <= below { preferredY = trigger.maxY + gap }
        else if height <= above || above > below { preferredY = trigger.minY - gap - height }
        else { preferredY = trigger.maxY + gap }
        return CGRect(x: min(max(trigger.minX, viewport.minX), viewport.maxX - width),
                      y: min(max(preferredY, viewport.minY), viewport.maxY - height),
                      width: width, height: height)
    }
}
