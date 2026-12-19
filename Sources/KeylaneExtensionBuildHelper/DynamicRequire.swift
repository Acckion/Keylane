import Foundation
#if SWIFT_PACKAGE
import KeylaneCore
#endif

/// Candidate bare requests only. esbuild resolves the actual static require calls.
enum DynamicPackageNames {
    private static let reserved = Set("""
        __proto__ constructor prototype _http_agent _http_client _http_common _http_incoming _http_outgoing _http_server
        _stream_duplex _stream_passthrough _stream_readable _stream_transform _stream_wrap _stream_writable
        _tls_common _tls_wrap react react-dom react-reconciler scheduler assert async_hooks buffer child_process cluster console
        constants crypto dgram diagnostics_channel dns domain events fs http http2 https inspector module
        net os path perf_hooks process punycode querystring readline repl sqlite stream string_decoder
        sys test timers tls trace_events tty url util v8 vm wasi worker_threads zlib sea
        """.split(whereSeparator: { $0.isWhitespace }).map(String.init))

    static func optional(_ request: String, from path: String) -> Bool {
        guard request.utf8.count <= 512, !request.hasSuffix(".node") else { return false }
        if request.hasPrefix("./") || request.hasPrefix("../") {
            let parts = path.split(separator: "/")
            let root = path.hasPrefix("src/") ? 1 : (path.hasPrefix("node_modules/@") ? 3 : 2)
            var depth = parts.count - root - 1
            for part in request.split(separator: "/", omittingEmptySubsequences: false) {
                if part == "." { continue }
                if part == ".." { depth -= 1 }
                else if safe(String(part)) { depth += 1 }
                else { return false }
                if depth < 0 { return false }
            }
            return true
        }
        let name = request.split(separator: "/", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if name.hasPrefix("@") {
            return request.contains("/") && !["@keylane", "@raycast"].contains(name) && safe(String(request.dropFirst()))
        }
        return !reserved.contains(name) && safe(request)
    }

    static func names(files: [MacOSExtensionBuild.File]) -> [String] {
        var packages = [String: Set<String>]()
        var manifests = [String: Data]()
        for file in files where file.path.hasPrefix("node_modules/") && file.path.utf8.count <= 512 {
            let parts = file.path.dropFirst(13).split(separator: "/", omittingEmptySubsequences: false)
            let size = parts.first?.first == "@" ? 2 : 1
            guard parts.count > size, !["@keylane", "@raycast"].contains(String(parts[0])),
                  size == 1 || safe(String(parts[0].dropFirst())),
                  safe(String(parts[size - 1])) else { continue }
            let name = parts.prefix(size).joined(separator: "/")
            let path = parts.dropFirst(size).joined(separator: "/")
            guard !reserved.contains(name), safe(path) else { continue }
            packages[name, default: []].insert(path)
            if path == "package.json" { manifests[name] = file.body }
        }

        var result = Set<String>()
        for name in packages.keys.sorted() {
            guard let paths = packages[name] else { continue }
            var manifest = [String: Any]()
            if let data = manifests[name] {
                guard data.count <= 256 * 1024,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                manifest = json
            }
            if let exports = manifest["exports"] {
                for key in publicKeys(exports, paths: paths) {
                    result.insert(name + key.dropFirst())
                }
            } else {
                let main = (manifest["main"] as? String) ?? "index"
                let base = main.hasPrefix("./") ? String(main.dropFirst(2)) : main
                let suffixes = [".js", ".json", ".cjs"]
                guard safe(base) else { continue }
                for path in paths where loadable(path) && path != "package.json" {
                    result.insert(name + "/" + path)
                }
                if paths.contains(base) && loadable(base) ||
                    suffixes.contains(where: { paths.contains(base + $0) || paths.contains(base + "/index" + $0) || paths.contains("index" + $0) }) {
                    result.insert(name)
                }
            }
            if result.count > 1024 { return [] }
        }
        return result.sorted()
    }

    private static func safe(_ path: String) -> Bool {
        path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && !part.hasPrefix(".") && part != "node_modules" &&
            part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
        }
    }

    private static func loadable(_ path: String) -> Bool {
        [".js", ".cjs", ".mjs", ".json"].contains(where: { path.hasSuffix($0) })
    }

    private static func target(_ value: Any, depth: Int = 0) -> String? {
        guard depth < 8 else { return nil }
        if let string = value as? String { return string }
        guard let conditions = value as? [String: Any],
              let next = conditions["require"] ?? conditions["default"] else { return nil }
        return target(next, depth: depth + 1)
    }

    private static func capture(_ pattern: String, _ value: String) -> String? {
        let pair = pattern.split(separator: "*", omittingEmptySubsequences: false)
        guard pair.count == 2, value.hasPrefix(pair[0]), value.hasSuffix(pair[1]),
              value.count > pair[0].count + pair[1].count else { return nil }
        return String(value.dropFirst(pair[0].count).dropLast(pair[1].count))
    }

    private static func publicKeys(_ exports: Any, paths: Set<String>) -> Set<String> {
        let object = exports as? [String: Any] ?? [:]
        let rules = object.keys.contains(where: { $0.hasPrefix(".") }) ? object : [".": exports]
        guard rules.count <= 512, rules.keys.allSatisfy({ $0 == "." || $0.hasPrefix("./") }) else { return [] }
        let patterns = rules.keys.filter { $0.contains("*") }.sorted {
            let lhs = $0.prefix(while: { $0 != "*" }).count
            let rhs = $1.prefix(while: { $0 != "*" }).count
            return lhs == rhs ? $0.count > $1.count : lhs > rhs
        }
        guard patterns.allSatisfy({ $0.utf8.count <= 512 && $0.filter { $0 == "*" }.count == 1 }),
              patterns.count <= 32, patterns.count * paths.count <= 32768 else { return [] }
        var keys = Set<String>()
        for (key, value) in rules {
            guard key.utf8.count <= 512, let file = target(value), file.utf8.count <= 512,
                  file.hasPrefix("./") else { continue }
            if key.contains("*") {
                for path in paths where loadable(path) {
                    guard let part = capture(file, "./" + path) else { continue }
                    let request = key.replacingOccurrences(of: "*", with: part)
                    // A more specific rule (including null) masks a broader wildcard.
                    guard request.utf8.count <= 512, safe(String(request.dropFirst(2))),
                          rules[request] == nil, patterns.first(where: { capture($0, request) != nil }) == key else { continue }
                    keys.insert(request)
                    if keys.count > 1024 { return [] }
                }
            } else if (key == "." || safe(String(key.dropFirst(2)))) && loadable(file) && paths.contains(String(file.dropFirst(2))) {
                keys.insert(key)
            }
        }
        return keys
    }
}

/// Resolve computed CommonJS calls inside the sealed project only. esbuild
/// rewrites free identifiers, leaving shadowed parameters and strings alone.
enum DynamicRequire {
    typealias Build = MacOSExtensionBuild

    private static func normalize(_ path: String, marker: String, scratch: URL, compiler: URL,
                                  compile: ([String]) throws -> Void) throws -> String {
        let temp = scratch.appendingPathComponent(UUID().uuidString + ".js")
        guard !FileManager.default.fileExists(atPath: temp.path) else { throw Build.Failure.collision }
        try compile([compiler.path, "./" + path, "--define:require=" + marker,
                     "--jsx=preserve", "--charset=utf8", "--tsconfig-raw={}", "--legal-comments=inline",
                     "--log-level=error", "--outfile=" + temp.lastPathComponent])
        let data = try Data(contentsOf: temp)
        try FileManager.default.removeItem(at: temp)
        guard let js = String(data: data, encoding: .utf8) else { throw Build.Failure.project }
        return js
    }

    // With no external flags, esbuild leaves unresolved guarded requires in
    // the metafile. Replace only those free calls, then validate a fully
    // closed bundle. A missing mandatory dependency still fails compilation.
    static func retryOptional(inputs: [String: Any], missing: Set<String>, scratch: URL, compiler: URL,
                              compile: ([String]) throws -> Void, rebuild: () throws -> Void) throws {
        var originals = [URL: Data]()
        var remaining = 8 * 1024 * 1024
        for (path, record) in inputs {
            guard let items = (record as? [String: Any])?["imports"] as? [[String: Any]] else { continue }
            let unresolved = items.filter {
                $0["external"] as? Bool == true && $0["kind"] as? String == "require-call"
                    && missing.contains($0["path"] as? String ?? "")
            }
            guard !unresolved.isEmpty else { continue }
            guard path.hasPrefix("src/") || (path.hasPrefix("node_modules/") && !path.hasPrefix("node_modules/@keylane/")),
                  originals.count < 32, unresolved.count <= 256 else { throw Build.Failure.response }
            let url = scratch.appendingPathComponent(path)
            let original = try Data(contentsOf: url)
            let marker = "__klOptional_" + Build.hash(original).prefix(24)
            guard original.range(of: Data(marker.utf8)) == nil else { throw Build.Failure.collision }
            var js = try normalize(path, marker: marker, scratch: scratch, compiler: compiler, compile: compile)
            var names = Set<String>()
            for item in unresolved {
                guard item["kind"] as? String == "require-call", let id = item["path"] as? String,
                      DynamicPackageNames.optional(id, from: path) else { throw Build.Failure.response }
                names.insert(id)
            }
            for id in names.sorted() {
                let call = marker + "(\"" + id + "\")"
                guard js.contains(call) else { throw Build.Failure.response }
                js = js.replacingOccurrences(of: call, with: "(() => { throw new Error(\"Cannot find module '\(id)'\"); })()")
            }
            js = js.replacingOccurrences(of: marker, with: "require")
            guard js.utf8.count <= remaining else { throw Build.Failure.limit }
            remaining -= js.utf8.count
            originals[url] = original
            try Data(js.utf8).write(to: url)
        }
        guard !originals.isEmpty else { throw Build.Failure.response }
        try rebuild()
        // A failed build discards the entire scratch directory. On success
        // restore every input before resolving the next command's aliases.
        for (url, original) in originals { try original.write(to: url) }
    }

    static func prepare(_ plan: Build.Plan, scratch: URL, compiler: URL,
                        compile: ([String]) throws -> Void) throws {
        let packages = DynamicPackageNames.names(files: plan.files)
        let roots = Set(packages.map { name in
            "node_modules/" + name.split(separator: "/").prefix(name.hasPrefix("@") ? 2 : 1).joined(separator: "/")
        }).union(["src"])
        func root(_ path: String) -> String {
            if path.hasPrefix("src/") { return "src" }
            return path.split(separator: "/").prefix(path.hasPrefix("node_modules/@") ? 3 : 2).joined(separator: "/")
        }
        let candidates = plan.files.filter {
            roots.contains(root($0.path)) && ["js", "jsx", "ts", "tsx", "cjs", "mjs"].contains(($0.path as NSString).pathExtension)
                && $0.body.range(of: Data("require".utf8)) != nil
        }
        guard !candidates.isEmpty else { return }
        let builtins = plan.files.contains(MacOSNodeModule.file)
            ? "return require('node:module').createRequire()(id);" : ""
        var budget = 8 * 1024 * 1024
        for file in candidates {
            // A fast negative check only. Let the compiler determine binding scope.
            guard let source = String(data: file.body, encoding: .utf8),
                  source.range(of: #"\brequire\s*\("#, options: .regularExpression) != nil else { continue }
            let marker = "__klLoad_" + Build.hash(file.body).prefix(24)
            guard !source.contains(marker) else { throw Build.Failure.collision }
            var js = try normalize(file.path, marker: marker, scratch: scratch, compiler: compiler, compile: compile)
            // Keep static imports, aliases and compile-time admission with esbuild.
            let literal = try NSRegularExpression(pattern: marker + #"(?=\((?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')\))"#)
            js = literal.stringByReplacingMatches(in: js, range: NSRange(js.startIndex..., in: js), withTemplate: "require")
            guard js.contains(marker + "(") else { continue }
            let dir = file.path.split(separator: "/").dropLast().map(String.init)
            var cases = ""
            let baseRoot = root(file.path)
            for item in plan.files where item.path.hasPrefix(baseRoot + "/") && !plan.entries.contains(item.path) {
                guard !item.path.dropFirst(baseRoot.count).contains("/node_modules/") else { continue }
                let ext = (item.path as NSString).pathExtension
                guard ["cjs", "js", "json"].contains(ext) else { continue }
                let parts = item.path.split(separator: "/").map(String.init)
                let common = zip(dir, parts.dropLast()).prefix { $0 == $1 }.count
                let rel = (common == dir.count ? "./" : String(repeating: "../", count: dir.count - common))
                    + parts.dropFirst(common).joined(separator: "/")
                cases += "case '\(item.path)': return require('\(rel)');\n"
            }
            let bare = packages.map { "case '\($0)': return require('\($0)');" }.joined(separator: "\n")
            js += """

            function \(marker)(request) {
              const id = String(request);
              if (id === '.' || id === '..' || id.startsWith('./') || id.startsWith('../')) {
                const parts = '\(dir.joined(separator: "/"))'.split('/');
                for (const segment of id.split('/')) {
                  if (!segment || segment === '.') continue;
                  if (segment !== '..') parts.push(segment);
                  else if (parts.length > \(baseRoot.split(separator: "/").count)) parts.pop();
                  else throw new Error("Cannot find module '" + id + "'");
                }
                const base = parts.join('/');
                for (const suffix of ['', '.js', '.json', '.cjs', '/index.js', '/index.json', '/index.cjs']) {
                  switch (base + suffix) {
                    \(cases)
                  }
                }
              } else {
                switch (id) {
                  \(bare)
                }
                \(builtins)
              }
              throw new Error("Cannot find module '" + id + "'");
            }

            """
            guard js.utf8.count <= budget else { throw Build.Failure.limit }
            budget -= js.utf8.count
            try Data(js.utf8).write(to: scratch.appendingPathComponent(file.path))
        }
    }
}
