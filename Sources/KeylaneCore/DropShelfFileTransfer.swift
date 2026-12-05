import Darwin
import Foundation

/// Local, explicit shelf actions. A branch of this batch never replaces an existing entry.
public enum DropShelfFileTransfer {
    public enum Operation { case copy, move }
    public enum Failure: LocalizedError {
        case crossVolumeMove, overlappingSources
        public var errorDescription: String? {
            switch self {
            case .crossVolumeMove: return "暂存架只支持同一磁盘卷内移动。跨卷请先复制，或在 Finder 中移动。"
            case .overlappingSources: return "所选位置互相包含。请只选择父文件夹或其中的文件。"
            }
        }
    }
    public struct Item {
        public let id: UUID
        public let source: URL
        public let name: String
        public init(id: UUID, source: URL, name: String) {
            self.id = id; self.source = source; self.name = name
        }
    }

    public struct Outcome {
        public let item: Item
        public let result: Result<URL, Error>
    }

    public static func copy(_ items: [Item], to folder: URL) -> [Outcome] {
        items.map { item in
            let result = Result {
                let target = try validatedDestination(for: item, in: folder)
                let manager = FileManager.default
                // Copy privately on the destination volume, then publish atomically
                // without clobbering anything created during a long copy.
                let staging = folder.appendingPathComponent(".keylane-shelf-" + UUID().uuidString, isDirectory: true)
                try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
                defer { try? manager.removeItem(at: staging) }
                let payload = staging.appendingPathComponent(item.name)
                try manager.copyItem(at: item.source, to: payload)
                try publish(payload, at: target)
                return target
            }
            return Outcome(item: item, result: result)
        }
    }

    public static func move(_ items: [Item], to folder: URL) -> [Outcome] {
        // Moving a selected parent could invalidate a selected child mid-batch.
        let paths = items.map { $0.source.resolvingSymlinksInPath().standardizedFileURL.path }
        let selected = Set(paths)
        return zip(items, paths).map { item, path in
            Outcome(item: item, result: Result {
                if paths.filter({ $0 == path }).count > 1 || selected.contains(where: {
                    $0 != path && (isDescendant(path, of: $0) || isDescendant($0, of: path))
                }) {
                    throw Failure.overlappingSources
                }
                let target = try validatedDestination(for: item, in: folder)
                // Exclusive rename guarantees no overwrite, no copy/delete fallback,
                // and no alteration of the source on a refused cross-volume move.
                try publish(item.source, at: target)
                return target
            })
        }
    }

    private static func isDescendant(_ path: String, of root: String) -> Bool {
        path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    private static func validatedDestination(for item: Item, in folder: URL) throws -> URL {
        guard item.source.isFileURL, folder.isFileURL, !item.name.isEmpty,
              item.name != ".", item.name != "..", !item.name.contains("/"), !item.name.utf8.contains(0) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let target = folder.appendingPathComponent(item.name)
        let sourcePath = item.source.resolvingSymlinksInPath().standardizedFileURL.path
        let folderPath = folder.resolvingSymlinksInPath().standardizedFileURL.path
        // Reject copying a directory into itself before staging any work.
        if sourcePath == folderPath || isDescendant(folderPath, of: sourcePath) {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        var existing = stat()
        if lstat(target.path, &existing) == 0 { throw CocoaError(.fileWriteFileExists) }
        let checkError = errno
        if checkError != ENOENT { throw NSError(domain: NSPOSIXErrorDomain, code: Int(checkError)) }
        return target
    }

    private static func publish(_ source: URL, at target: URL) throws {
        guard renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) != 0 else { return }
        let failure = errno
        if failure == EEXIST || failure == ENOTEMPTY { throw CocoaError(.fileWriteFileExists) }
        if failure == EXDEV { throw Failure.crossVolumeMove }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
    }
}
