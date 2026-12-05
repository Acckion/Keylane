import AppKit
import CoreServices
import Foundation
import KeylaneCore

/// Live filesystem events and a serial, non-starving snapshot publisher.
final class ApplicationDiscovery {
    private let watcher = FolderChangeWatcher(latency: 0.15)
    private let scanner = DispatchQueue(label: "org.keylane.applications.discover", qos: .utility)
    private var pending: DispatchWorkItem?
    private var scanRequest: DispatchWorkItem?
    private var needsRefresh = false
    private var generation = 0
    private var roots: [String] = []
    private var mountObservers: [NSObjectProtocol] = []
    private var customDepth: Int?
    private var excluded: Set<String> = []
    var updated: (([CatalogApplication], Double) -> Void)?
    var failed: ((String) -> Void)?

    deinit { stop() }

    func configure(roots: [String], excluded: Set<String>, customDepth: Int? = nil) {
        stop()
        self.roots = roots
        self.excluded = excluded
        self.customDepth = customDepth
        guard !roots.isEmpty else { updated?([], 0); return }
        let notifications = NSWorkspace.shared.notificationCenter
        mountObservers = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification].map { name in
            notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.rebuildWatch()
            }
        }
        watcher.batchChanged = { [weak self] batch in
            guard let self else { return }
            if batch.rebuildWatch { self.rebuildWatch() }
            else if batch.events.contains(where: Self.affectsCatalog) { self.refresh() }
        }
        startWatcher()
        refresh()
    }

    private func rebuildWatch() {
        // Do not replace the stream inside its own callback.
        let current = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == current, !self.roots.isEmpty else { return }
            self.startWatcher(force: true)
            self.refresh()
        }
    }

    private func startWatcher(force: Bool = false) {
        watcher.start(roots: roots, force: force)
        if !watcher.isWatching { failed?("文件变化监听启动失败，可手动刷新应用列表。") }
    }

    static func affectsCatalog(_ event: FolderChangeWatcher.Event) -> Bool {
        let parts = event.path.split(separator: "/")
        if let bundle = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") }) {
            // Observe staged installs, identifier changes and localization, not code or
            // resources written continuously inside a bundle that is already registered.
            let remainder = parts.dropFirst(bundle + 1)
            // An atomic move of Contents need not produce individual Info.plist events.
            if remainder.count == 1, remainder.first == "Contents", event.isReplacement { return true }
            return remainder.isEmpty || remainder.last == "Info.plist" || remainder.last == "InfoPlist.strings"
                || remainder.last == "InfoPlist.loctable"
        }
        // Moving in a directory or changing a Finder alias can introduce a bundle.
        // Ordinary writes to non-bundle paths do not disturb the catalog.
        return event.isReplacement || event.flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemFinderInfoMod) != 0
    }

    func refresh() {
        guard !roots.isEmpty else { return }
        if scanRequest != nil { needsRefresh = true; return }
        if pending != nil { return } // Coalesce without postponing forever on a live directory.
        let version = generation
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.generation == version else { return }
            self.pending = nil
            self.scan(version: version)
        }
        pending = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: task)
    }

    private func scan(version: Int) {
        let request = DispatchWorkItem {}
        scanRequest = request
        let paths = roots, excluded = excluded, customDepth = customDepth
        let started = ProcessInfo.processInfo.systemUptime
        scanner.async { [weak self] in
            let apps = ApplicationCatalog.scan(roots: paths, excluded: excluded, customDepth: customDepth,
                                               isCancelled: { request.isCancelled })
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == version, !request.isCancelled else { return }
                self.scanRequest = nil
                self.updated?(apps, ProcessInfo.processInfo.systemUptime - started)
                if self.needsRefresh { self.needsRefresh = false; self.refresh() }
            }
        }
    }

    func stop() {
        generation += 1
        pending?.cancel(); pending = nil
        scanRequest?.cancel(); scanRequest = nil
        needsRefresh = false
        roots = []; excluded = []
        watcher.stop()
        for observer in mountObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        mountObservers.removeAll()
    }
}
