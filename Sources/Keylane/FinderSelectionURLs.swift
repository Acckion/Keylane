import AppKit

enum FinderSelectionURLs {
    static func read() -> [URL]? {
        let source = """
            with timeout of 2 seconds
                tell application id "com.apple.finder"
                    set outputPaths to {}
                    set itemsSelected to selection
                    repeat with itemIndex from 1 to (count of itemsSelected)
                        if itemIndex > 16 then exit repeat
                        set end of outputPaths to POSIX path of (item itemIndex of itemsSelected as alias)
                    end repeat
                    return outputPaths
                end tell
            end timeout
            """
        guard let script = NSAppleScript(source: source) else { return nil }
        var failure: NSDictionary?
        let reply = script.executeAndReturnError(&failure)
        guard failure == nil else { return nil }
        guard reply.numberOfItems > 0 else { return [] }
        return (1...min(16, reply.numberOfItems)).compactMap { index in
            guard let path = reply.atIndex(index)?.stringValue, path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path)
        }
    }
}
