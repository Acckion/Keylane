import Foundation

/// Form pickers prefer their trigger but can float inside the launcher when
/// neither adjacent gap is large enough. All measurements are logical points.
public enum LauncherPickerMenuGeometry {
    public static let screenMinimumHeight: CGFloat = 252

    /// Screen-visible bounds are used instead of the launcher content rectangle.
    /// If neither side fits the minimum, use the larger gap and scroll there.
    public static func screenViewport(trigger: CGRect, visibleScreen: CGRect) -> CGRect {
        adjacentViewport(trigger: trigger, viewport: visibleScreen, minimumHeight: screenMinimumHeight)
    }

    public static func visibleRows(in viewport: CGRect, chromeHeight: CGFloat = 66,
                                   rowHeight: CGFloat = 43, maximum: Int = 8) -> Int {
        min(maximum, max(1, Int((max(0, viewport.height) - chromeHeight) / rowHeight)))
    }

    /// Preserve the field and use scroll capacity on the preferred side.
    public static func adjacentViewport(trigger: CGRect, viewport: CGRect,
                                        minimumHeight: CGFloat = 123, gap: CGFloat = 6) -> CGRect {
        let belowY = min(viewport.maxY, max(viewport.minY, trigger.maxY + gap))
        let aboveEnd = max(viewport.minY, min(viewport.maxY, trigger.minY - gap))
        let below = CGRect(x: viewport.minX, y: belowY, width: viewport.width, height: viewport.maxY - belowY)
        let above = CGRect(x: viewport.minX, y: viewport.minY, width: viewport.width, height: aboveEnd - viewport.minY)
        if below.height >= minimumHeight || below.height >= above.height { return below }
        return above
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
