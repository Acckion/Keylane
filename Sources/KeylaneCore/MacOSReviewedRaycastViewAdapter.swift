import Foundation

/// Converts a reviewed React command into the entry points understood by the
/// signed view runner. Ordinary extensions cannot opt themselves into this route.
package enum MacOSReviewedRaycastViewAdapter {
    package static let modulePath = MacOSExtensionBuild.reactViewRuntimeModule

    package static let files = files(for: .node)

    static func files(for profile: MacOSNodeSemantics) -> [RaycastStoreBuildProject.File] {
        [
            .init(path: modulePath, body: Data(source(for: profile).utf8)),
            .init(path: "node_modules/@keylane/reviewed-view/package.json",
                  body: Data(#"{"name":"@keylane/reviewed-view","main":"index.cjs"}"#.utf8)),
            .init(path: "node_modules/@keylane/reviewed-view/cache.js", body: Data(MacOSReviewedRaycastCache.source(for: profile).utf8)),
            .init(path: "node_modules/@raycast/api/index.js", body: Data([MacOSReviewedRaycastValues.source(for: profile),
                              MacOSReviewedRaycastLocalStorage.source, api].joined(separator: "\n").utf8)),
            .init(path: "node_modules/@raycast/api/package.json",
                  body: Data(#"{"name":"@raycast/api","type":"module","main":"index.js"}"#.utf8)),
            .init(path: "node_modules/@raycast/utils/index.js", body: Data([utils, MacOSReviewedRaycastFormAdapter.utils, MacOSReviewedRaycastUtilityCache.source, MacOSReviewedRaycastDataHooks.source, MacOSReviewedRaycastDataAPI.source, MacOSReviewedRaycastDataAPI.view]
                        .joined(separator: "\n").utf8)),
            .init(path: "node_modules/@raycast/utils/package.json",
                  body: Data(#"{"name":"@raycast/utils","type":"module","main":"index.js"}"#.utf8)),
        ]
    }

    package static let dependencies: [RaycastStoreDependencyPlan.Node] = [
        node("react", "19.0.0", "V8AVnmPIICiWpGfm6GLzCR/W5FXLchHop40W4nXBmdlEceh16rCN8O8LNWm5bh5XUX91fh7KpA+W0TgMKmgTpQ=="),
        node("react-reconciler", "0.31.0", "7Ob7Z+URmesIsIVRjnLoDGwBEG/tVitidU0nMsqX/eeJaLY89RISO/10ERe0MqmzuKUUB1rmY+h1itMbUHg9BQ==", edges: [
            .init(name: "scheduler", requestedVersion: "^0.25.0", kind: .production,
                  targetPath: "node_modules/scheduler", optionalPeer: false),
            .init(name: "react", requestedVersion: "^19.0.0", kind: .peer,
                  targetPath: "node_modules/react", optionalPeer: false),
        ]),
        node("scheduler", "0.25.0", "xFVuu11jh+xcO7JOAGJNOXld8/TcEHK/4CituBUeUb5hqxJLj9YuemAEuvm9gQ/+pgXYfbQuqAkiYu+u7YEsNA==")
    ]

    /// Explicitly selected only by trusted callers; no extension can request a profile.
    package enum RendererProfile { case legacy, react1931 }

    private static let react1931Dependencies: [RaycastStoreDependencyPlan.Node] = [
        node("react", "19.3.1", "QNhWdt7nrgVWWQG58QuGsAR3jv3Hbe4mb4vz7w2csnHavciZJgda1CPNaldF6eVxv90ud3jUXpKlHL69gO38yw=="),
        node("react-reconciler", "0.33.0", "KetWRytFv1epdpJc3J4G75I4WrplZE5jOL7Yq0p34+OVOKF4Se7WrdIdVC45XsSSmUTlht2FM/fM1FZb1mfQeA==", edges: [
            .init(name: "scheduler", requestedVersion: "^0.27.0", kind: .production,
                  targetPath: "node_modules/scheduler", optionalPeer: false),
            .init(name: "react", requestedVersion: "^19.2.0", kind: .peer,
                  targetPath: "node_modules/react", optionalPeer: false),
        ]),
        node("scheduler", "0.27.0", "eNv+WrVbKu1f3vbYJT/xtiF5syA5HPIMtf9IgY/nKg0sWqzAUEvqY/xm7OcZc/qafLx/iO9FgOmeSAp4v5ti/Q==")
    ]

    package static func files(retainingLicense license: Data) throws -> [RaycastStoreBuildProject.File] {
        try licensedFiles(license, profile: .node)
    }

    private static func licensedFiles(_ license: Data, profile: MacOSNodeSemantics) throws -> [RaycastStoreBuildProject.File] {
        guard license.count <= 4_096, let notice = String(data: license, encoding: .utf8), !notice.contains("*/") else {
            throw RaycastStoreDependencyArchive.Failure.integrity
        }
        let header = Data(("/*!\n" + notice + "\n*/\n").utf8)
        return files(for: profile).map { $0.path == modulePath ? .init(path: $0.path, body: header + $0.body) : $0 }
    }

    package static func stagedFiles(retainingLicense license: Data) throws -> [RaycastStoreBuildProject.File] {
        try stagedFiles(retainingLicense: license, profile: .node)
    }

    static func stagedFiles(retainingLicense license: Data, profile: MacOSNodeSemantics) throws -> [RaycastStoreBuildProject.File] {
        try licensedFiles(license, profile: profile).compactMap { file in
            switch file.path {
            case "node_modules/@raycast/api/index.js": return .init(path: MacOSExtensionBuild.viewAPIAdapterPath, body: file.body)
            case "node_modules/@raycast/utils/index.js": return .init(path: MacOSExtensionBuild.viewUtilsAdapterPath, body: file.body)
            case "node_modules/@raycast/api/package.json", "node_modules/@raycast/utils/package.json": return nil
            default: return file
            }
        }
    }

    private static func node(_ name: String, _ version: String, _ digest: String,
                             edges: [RaycastStoreDependencyPlan.Edge] = []) -> RaycastStoreDependencyPlan.Node {
        .init(path: "node_modules/" + name, name: name, version: version, dev: false, optional: false, devOptional: false,
            os: nil, cpu: nil, hasNativeBuild: false, edges: edges, blockers: [],
            registryTarball: URL(string: "https://registry.npmjs.org/\(name)/-/\(name)-\(version).tgz"), integrity: "sha512-" + digest)
    }

    static func dependencies(for source: RaycastStoreSource, target: RaycastStoreBuildDependencies.Target,
                             version: String?) -> [RaycastStoreDependencyPlan.Node] {
        guard target == .macOSArm64, let version,
              let entries = try? MacOSReviewedRaycastCommand.buildEntries(for: source, apiVersion: version),
              entries.contains(where: { ($0.mode == .view || $0.mode == .menuBar) && MacOSReviewedViewSession.canRun($0.capabilities) })
        else { return [] }
        return dependencies
    }

    static func stagingDependencies(for source: RaycastStoreSource, target: RaycastStoreBuildDependencies.Target,
                                    selection: RaycastStoreBuildDependencies,
                                    rendererProfile: RendererProfile = .legacy) throws -> (archives: [RaycastStoreDependencyPlan.Node], usesRenderer: Bool) {
        var legacyRuntime = dependencies(for: source, target: target, version: selection.runtimeAPIVersion)
        #if KEYLANE_LOCAL_STORE_TEST
        if !selection.localEntries.isEmpty {
            if rendererProfile == .react1931 {
                guard source == MacOSLocalTrialSource.vscode, selection.runtimeAPIVersion == "2.15.1",
                      selection.localEntries.contains(where: {
                          $0.mode == .view && MacOSReviewedViewSession.canRun($0.capabilities)
                      }) else { throw RaycastStoreArtifactSeal.Failure.recipe }
            }
            guard target == .macOSArm64,
                  selection.localEntries.allSatisfy({ $0.slug == source.slug && $0.revision == source.revision })
            else { throw RaycastStoreArtifactSeal.Failure.recipe }
            if selection.localEntries.contains(where: { $0.mode == .view }) { legacyRuntime = dependencies }
        }
        #endif
        let runtime: [RaycastStoreDependencyPlan.Node]
        switch rendererProfile {
        case .legacy:
            runtime = legacyRuntime
        case .react1931:
            let stagedIdentity = react1931Dependencies.compactMap { node -> RendererReceiptIdentity.Archive? in
                guard let integrity = node.integrity else { return nil }
                return .init(name: node.name, version: node.version, integrity: integrity)
            }
            guard stagedIdentity == RendererReceiptIdentity.react1931.archives,
                  !legacyRuntime.isEmpty,
                  let lockedReact = selection.packages.first(where: { $0.path == "node_modules/react" }),
                  let pinnedReact = react1931Dependencies.first,
                  lockedReact.name == pinnedReact.name, lockedReact.version == pinnedReact.version, lockedReact.integrity == pinnedReact.integrity else {
                throw RaycastStoreDependencyArchive.Failure.integrity
            }
            runtime = react1931Dependencies
        }
        let byPath = Dictionary(uniqueKeysWithValues: runtime.map { ($0.path, $0) })
        var ordinary: [RaycastStoreDependencyPlan.Node] = []
        for node in selection.packages {
            if let pinned = byPath[node.path] {
                guard pinned.integrity == node.integrity else { throw RaycastStoreDependencyArchive.Failure.integrity }
            } else {
                ordinary.append(node)
            }
        }
        let webURL = target == .macOSArm64 && selection.runtimeAPIVersion != nil && MacOSReviewedStoreTool.reviewedSDK(for: source) == nil ? MacOSNodeWebURL.dependencies : []
        guard ordinary.allSatisfy({ !isReservedNodeAdapterPath($0.path) }) else {
            throw RaycastStoreDependencyArchive.Failure.integrity
        }
        return (ordinary + runtime + webURL, !runtime.isEmpty)
    }

    static func isReservedNodeAdapterPath(_ path: String) -> Bool {
        let candidate = path.lowercased()
        return [MacOSNodeWebURL.root, MacOSNodeProcess.root, MacOSNodeAsyncHooks.root, MacOSNodeQueryString.root, MacOSNodePunycode.root, MacOSNodeAssert.root, MacOSNodeStringDecoder.root, MacOSNodeDiagnostics.root, MacOSNodeEvents.root, MacOSNodeCrypto.root, MacOSNodeZlib.root, MacOSNodeDgram.root, MacOSNodeStream.root, "node_modules/@keylane/node-bounded-transform", MacOSNodeBuffer.root, MacOSNodeTimers.root, MacOSNodeHTTPHeaders.root, MacOSNodeModule.root, MacOSNodeConsole.root, "node_modules/@keylane/react-jsx-dev", "node_modules/@keylane/node-path", "node_modules/@keylane/node-util", "node_modules/@keylane/node-os"]
            .map { $0.lowercased() }.contains { candidate == $0 || candidate.hasPrefix($0 + "/") }
    }

    package static func plan(files: [MacOSExtensionBuild.File], entries: [String]) throws -> MacOSExtensionBuild.Plan {
        try plan(files: files, entries: entries, wrapped: Set(entries), perEntryAdapter: false)
    }

    static func installationPlan(project: RaycastStoreBuildProject, manifest: RaycastExtensionManifest,
                                 commandGrants: [String: Set<String>], toolEntries: [String] = []) throws -> MacOSExtensionBuild.Plan {
        let files = project.files.map { MacOSExtensionBuild.File(path: $0.path, body: $0.body) }
        let entries = manifest.commands.map(\.entry) + toolEntries
        let views = Set(manifest.commands.filter {
            $0.mode != .noView && MacOSReviewedViewSession.canRun(commandGrants[$0.id] ?? [])
        }.map(\.entry))
        let timerViews = Set(views.filter { entry in
            let matching = manifest.commands.filter { $0.entry == entry }
            return !matching.isEmpty && matching.allSatisfy { $0.mode == .view && (commandGrants[$0.id] ?? []).contains(MacOSNoViewCapabilities.timers) }
        })
        let generated = try MacOSReviewedIdentifierGeneration.buildFiles(files, entries: entries, source: project.source)
        let projected = try MacOSReviewedUnixTimestamp.buildFiles(generated, entries: entries, source: project.source)
        let clipboard = try MacOSReviewedBatch19.buildFiles(projected, entries: entries, source: project.source)
        let transforms = try MacOSReviewedChangeCase.buildFiles(clipboard, entries: entries, source: project.source)
        let plainText = try MacOSReviewedMarkdownPlainText.buildFiles(transforms, entries: entries, source: project.source)
        let json = try MacOSReviewedJSONFormat.buildFiles(plainText, entries: entries, source: project.source)
        let dice = try MacOSReviewedCustomDice.buildFiles(json, entries: entries, source: project.source)
        #if KEYLANE_LOCAL_STORE_TEST
        if project.usesLocalEntries {
            let staged = MacOSReviewedStoreTool.wrap(dice, entries: toolEntries, source: project.source)
            return try MacOSExtensionBuild.Plan.localViews(files: staged, entries: entries,
                                                         views: views, timerViews: timerViews, localSQLiteImports: true)
        }
        #endif
        return try plan(files: MacOSReviewedStoreTool.wrap(dice, entries: toolEntries, source: project.source),
                        entries: entries, wrapped: views, perEntryAdapter: true, timerViews: timerViews)
    }

    package static func plan(files: [MacOSExtensionBuild.File], entries: [String], wrapped: Set<String>,
                             perEntryAdapter: Bool, timerViews: Set<String> = []) throws -> MacOSExtensionBuild.Plan {
        var staged: [MacOSExtensionBuild.File] = []
        for file in files {
            guard wrapped.contains(file.path) else { staged.append(file); continue }
            let path = file.path as NSString
            let original = "__keylane-view-" + path.lastPathComponent
            let sibling = path.deletingLastPathComponent + "/" + original
            staged.append(.init(path: file.path, body: wrapper(command: original)))
            staged.append(.init(path: sibling, body: file.body))
        }
        return try .init(files: staged, entries: entries, viewEntries: perEntryAdapter && !wrapped.isEmpty ? Array(wrapped) : nil, timerViewEntries: timerViews.isEmpty ? nil : Array(timerViews))
    }

    private static let api = #"""
    import runtime from "@keylane/reviewed-view";
    if (runtime.oauthAuthorize) {
      PKCEClient.prototype.authorize = async function(request) {
        const url = typeof request?.toURL === "function" ? request.toURL() : request?.url;
        if (typeof url !== "string") throw new TypeError("Missing OAuth request URL");
        const state = new URL(url).searchParams.getAll("state");
        if (state.length !== 1 || !state[0]) throw new Error("Invalid OAuth request state");
        if (request.state !== undefined && request.state !== state[0]) throw new Error("OAuth request state mismatch");
        const callback = await runtime.oauthAuthorize(url);
        if (typeof callback !== "string") throw new Error("Invalid OAuth response");
        const params = new URL(callback).searchParams;
        const returned = params.getAll("state");
        if (returned.length !== 1 || returned[0] !== state[0]) throw new Error("OAuth response state mismatch");
        if (params.has("error")) throw new Error("OAuth authorization denied");
        const codes = params.getAll("code");
        if (codes.length !== 1 || !codes[0]) throw new Error("Invalid OAuth authorization code");
        return { authorizationCode: codes[0] };
      };
    }
    export { Cache, __keylaneReadCacheIndex } from "@keylane/reviewed-view/cache.js";
    export const { AI, captureException, __keylaneReadSelectedFile, __keylaneHasQueriedDatabase, __keylaneIsSelectedDirectory, __keylaneSelectedLinkInfo, getSelectedFinderItems, getSelectedText, getFrontmostApplication, getApplications, getDefaultApplication, WindowManagement, BrowserExtension, Clipboard, copyTextToClipboard, pasteText, clearClipboard, open, showInFinder, trash, Action, ActionPanel, Detail, List, Grid, Form, MenuBarExtra, environment, launchCommand, updateCommandMetadata, getPreferenceValues, openExtensionPreferences, openCommandPreferences, ListItem, ListSection, SubmitFormAction, ActionPanelItem, ActionPanelSection,
      ActionPanelSubmenu, PushAction, confirmAlert, Toast, ToastStyle, showToast, render,
      showHUD, closeMainWindow, clearSearchBar, popToRoot,
      Navigation, useNavigation, useActionPanel, useId } = runtime;
    export const { FormCheckbox, FormDatePicker, FormDropdown, FormDropdownItem, FormDropdownSection,
      FormSeparator, FormTagPicker, FormTagPickerItem, FormTextArea, FormTextField } = runtime;
    export const CopyToClipboardAction = Action.CopyToClipboard, PasteAction = Action.Paste,
      OpenAction = Action.Open, OpenInBrowserAction = Action.OpenInBrowser, OpenWithAction = Action.OpenWith,
      ShowInFinderAction = Action.ShowInFinder, TrashAction = Action.Trash;
    """#

    package static func wrapper(command module: String) -> Data {
        MacOSExtensionBuild.viewWrapper(command: module)
    }

    // Only reviewed utility exports are included in the view bundle.
    private static let utils = #"""
    import { Toast, showToast } from "@raycast/api";
    export function showFailureToast(error, options) {
      const title = options?.title ?? "Something went wrong";
      const message = options?.message ?? String(error?.message ?? error).slice(0, 512);
      return showToast({ title, message, style: Toast.Style.Failure,
        primaryAction: options?.primaryAction, secondaryAction: options?.secondaryAction });
    }
    """#

    private static func source(for profile: MacOSNodeSemantics) -> String {
    #"""
    // App-owned Raycast view projection. No filesystem, network, or native-effect bridge.
    const grants = new Set(globalThis.__keylaneViewCapabilities ?? []);
    const diagnosticsAllowed = grants.has("diagnostics.capture");
    let exceptionCategories = [], exceptionCount = 0;
    function captureException(exception) {
      if (!diagnosticsAllowed || exceptionCount >= 16) return;
      exceptionCount++;
      exceptionCategories.push(typeof exception);
    }
    function takeExceptionCategories() {
      if (!exceptionCategories.length) return undefined;
      const result = exceptionCategories;
      exceptionCategories = [];
      return result;
    }
    const virtualSQLiteEnabled = globalThis.__keylaneVirtualSQLite === true;
    const timersEnabled = globalThis.__keylaneViewTimers === true;
    delete globalThis.__keylaneViewTimers;
    delete globalThis.__keylaneViewCapabilities;
    const selectedLinks = new Map(Object.entries(globalThis.__keylaneSelectedLinks ?? {}));
    delete globalThis.__keylaneSelectedLinks;
    function __keylaneSelectedLinkInfo(name) { return selectedLinks.get(name); }
    const directoryAliases = new Set(globalThis.__keylaneDirectoryAliases ?? []);
    delete globalThis.__keylaneDirectoryAliases;
    function __keylaneIsSelectedDirectory(name) { return directoryAliases.has(name); }
    const initialDatabaseAlias = virtualSQLiteEnabled ? globalThis.__keylaneDatabaseAlias : undefined;
    delete globalThis.__keylaneDatabaseAlias;
    delete globalThis.__keylaneVirtualSQLite;
    const scheduled = new Map();
    let timer = 0;
    const schedule = callback => {
      if (scheduled.size >= 128) throw new Error("Renderer queue full");
      scheduled.set(++timer, callback);
      return timer;
    };
    const cancel = id => scheduled.delete(id);
    // React's scheduler needs a turn queue without ambient timers. Command code
    // has no wall-clock timer API. Drain only during a supervised request.
    globalThis.setTimeout = schedule;
    globalThis.clearTimeout = cancel;
    const React = require("react");
    const reconciler = require("react-reconciler");
    const { DiscreteEventPriority } = require("react-reconciler/constants");

    const noop = () => {};
    const empty = Object.freeze({});
    const create = (type, props, _root, _context, handle) => ({ type, props, key: handle?.return?.key, children: [] });
    let nextFieldFocus = 0, nextFieldReset = 0;
    const fieldHandles = new WeakMap();
    function publicInstance(node) {
      if (node.type !== "field") return null;
      let handle = fieldHandles.get(node);
      if (!handle) {
        handle = Object.freeze({ focus() {
          if (!node.detached && nextFieldFocus < 2147483647) node.focusRequest = ++nextFieldFocus;
        }, reset() {
          if (!node.detached && nextFieldReset < 2147483647) node.resetRequest = ++nextFieldReset;
        } });
        fieldHandles.set(node, handle);
      }
      return handle;
    }
    const remove = (parent, child) => {
      const index = parent.children.indexOf(child);
      if (index !== -1) parent.children.splice(index, 1);
    };
    const append = (parent, child) => {
      remove(parent, child);
      parent.children.push(child);
    };
    const insert = (parent, child, before) => {
      remove(parent, child);
      const index = parent.children.indexOf(before);
      if (index < 0) throw new Error("Unknown renderer node");
      parent.children.splice(index, 0, child);
    };
    let priority = DiscreteEventPriority, error;
    const report = failure => { error = failure ?? new Error("React render failed"); };
    const renderer = reconciler({
      supportsMutation: true,
      supportsPersistence: false,
      supportsHydration: false,
      isPrimaryRenderer: true,
      getRootHostContext: () => empty,
      getChildHostContext: () => empty,
      getPublicInstance: publicInstance,
      prepareForCommit: () => null,
      resetAfterCommit: noop,
      preparePortalMount: noop,
      createInstance: create,
      createTextInstance: text => create("text", { text }),
      appendInitialChild: append,
      finalizeInitialChildren: () => false,
      shouldSetTextContent: () => false,
      scheduleTimeout: schedule,
      cancelTimeout: cancel,
      noTimeout: -1,
      appendChild: append,
      appendChildToContainer: append,
      insertBefore: insert,
      insertInContainerBefore: insert,
      removeChild: remove,
      removeChildFromContainer: remove,
      clearContainer: target => { target.children.length = 0; },
      commitUpdate: (node, _type, _previous, props) => { node.props = props; },
      commitTextUpdate: (node, _previous, text) => { node.props.text = text; },
      detachDeletedInstance: node => { node.detached = true; },
      hideInstance: node => { node.hidden = true; },
      unhideInstance: node => { node.hidden = false; },
      hideTextInstance: node => { node.hidden = true; },
      unhideTextInstance: node => { node.hidden = false; },
      setCurrentUpdatePriority: level => { priority = level; },
      getCurrentUpdatePriority: () => priority,
      resolveUpdatePriority: () => priority || DiscreteEventPriority,
      trackSchedulerEvent: noop,
      resolveEventType: () => null,
      resolveEventTimeStamp: () => Date.now(),
      shouldAttemptEagerTransition: () => false,
      maySuspendCommit: () => false,
    });
    delete globalThis.setTimeout;
    delete globalThis.clearTimeout;
    const guestTimers = new Map();
    let nextGuestTimer = 0;
    let timerOps = [];
    if (timersEnabled) {
      const guestSchedule = (callback, delay, repeat, args) => {
        if (typeof callback !== "function") return 0;
        if (guestTimers.size >= 32 || timerOps.length >= 64 || nextGuestTimer >= 65535) throw new Error("Invalid view timer");
        // Coercion may schedule or cancel timers. Reserve the handle first,
        // but publish nothing to the host until conversion succeeds.
        const id = ++nextGuestTimer;
        const receiver = { callback, args, repeats: repeat };
        const item = { receiver, repeat, ms: undefined };
        guestTimers.set(id, item);
        try {
          // Coerce once. NaN and negative delays use the next eligible host tick.
          const delayMS = Number(delay);
          if (delayMS > 60000) throw new Error("Invalid view timer delay");
          if (!guestTimers.has(id)) return id;
          if (timerOps.length >= 64) throw new Error("Timer queue full");
          item.ms = delayMS > 0 ? delayMS : 0;
          timerOps.push({id, delay: item.ms});
          return id;
        } catch (failure) {
          guestTimers.delete(id);
          throw failure;
        }
      };
      const guestCancel = value => {
        const id = Number(value);
        const item = guestTimers.get(id);
        if (!item) return;
        if (item.ms === undefined) {
          guestTimers.delete(id);
          return;
        }
        if (timerOps.length >= 64) throw new Error("Timer queue full");
        guestTimers.delete(id);
        timerOps.push({id, cancel:true});
      };
      globalThis.setTimeout = (callback, delay, ...args) => guestSchedule(callback, delay, false, args);
      globalThis.setInterval = (callback, delay, ...args) => guestSchedule(callback, delay, true, args);
      globalThis.setImmediate = (callback, ...args) => guestSchedule(callback, 0, false, args);
      globalThis.clearTimeout = globalThis.clearInterval = globalThis.clearImmediate = guestCancel;
      const bindTimers = globalThis.__keylaneBindViewTimers;
      delete globalThis.__keylaneBindViewTimers;
      if (typeof bindTimers === "function") bindTimers();
      Object.defineProperty(globalThis, "__keylaneViewTimerReady", {value:true, writable:false, configurable:false});
    }
    const h = React.createElement;
    const { Page, isPending } = require("../react-jsx-dev/async.cjs");
    const tree = create("root", {});
    const root = renderer.createContainer(tree, 1, null, false, null, "keylane-view", report, report, report, noop);
    const stack = [];
    const panels = new Map();
    let alert, toast, copyActionReceipt, handlers = new Map(), fallback, userActionPage;
    let entryStarted = false;
    const update = () => {
      renderer.updateContainerSync(stack.map(({ node, id }, index) =>
        h(Page.Provider, { key: id, value: id },
          h("page", { id, active: index === stack.length - 1 }, node, panels.get(id)))), root, null);
    };
    let nextPage = 0;
    const navigation = Object.freeze({
      push(node, onPop) {
        if (stack.length >= 16 || !React.isValidElement(node)) throw new Error("Invalid destination");
        retireAIRequests(stack.at(-1)?.id);
        stack.push({ node, id: ++nextPage, onPop }); update();
      },
      pop() {
        if (stack.length <= 1) return;
        const leaving = stack.pop();
        retireAIRequests(leaving.id);
        panels.delete(leaving.id);
        listState.delete(leaving.id);
        formValues.delete(leaving.id);
        update();
        leaving.onPop?.();
      },
    });

    const useNavigation = () => navigation;
    const Navigation = Object.freeze({ useNavigation });

    // A reviewed view has one session. Surface timer failures through its
    // snapshot, including falsy throws, without exporting guest error details.
    function reportTimerFailure() {
      report(new Error("View timer callback failed"));
    }
    // Timers ignore arbitrary return values. Use the intrinsic Promise brand
    // check so an unrelated object's "then" getter cannot execute guest code.
    const subscribeTimer = Function.prototype.call.bind(Promise.prototype.then);
    function observeTimer(result) {
      if (result === null || typeof result !== "object") return;
      try { subscribeTimer(result, undefined, reportTimerFailure); }
      catch { /* Not a subscribable native promise. */ }
    }
    function observe(result) {
      if (result && typeof result.then === "function") Promise.resolve(result).catch(report);
    }
    function render(node) {
      if (!React.isValidElement(node)) throw new Error("Expected React element");
      if (stack.length === 0) stack.push({ node, id: ++nextPage });
      else stack[0].node = node;
      update();
    }
    const Action = props => h("action", props);
    Action.Style = Object.freeze({ Regular: "regular", Destructive: "destructive" });
    Action.Push = ({ target, onPush, onPop, ...props }) =>
      h(Action, { ...props, onAction: () => { navigation.push(target, onPop); onPush?.(); } });
    const copyHandlers = new WeakSet();
    Action.CopyToClipboard = ({ content, title = "Copy to Clipboard", onCopy, ...props }) => {
      const onAction = () => {
        const concealed = props.concealed ?? props.transient;
        const copied = (async () => desktopRead("operation", "clipboard.write",
          clipboardPayload("copy", content, { concealed }, true), true))();
        return copied.then(async ({ receipt }) => {
          try { await onCopy?.(content); }
          finally { if (typeof receipt === "string") copyActionReceipt = receipt; }
        }, () =>
          showToast({ style: Toast.Style.Failure, title: "Could Not Copy to Clipboard" }));
      };
      copyHandlers.add(onAction);
      return h(Action, { ...props, title, icon: props.icon ?? "copy-clipboard-16", onAction });
    };
    function desktop(kind, fields = {}) {
      const capability = {
        copy: "clipboard.write", paste: "clipboard.paste", clear: "clipboard.clear", browser: "desktop.web.open",
        open: "files.selection.open", openWith: "files.selection.open", reveal: "files.selection.open", preview: "files.selection.open", trash: "files.selection.trash",
      }[kind];
      effect(capability, "desktop", JSON.stringify({ kind, ...fields }));
    }
    async function desktopRead(method, capability, url, interactive = false) {
      const reply = await requestData({ method, url }, [], { capability, interactive });
      const decoded = globalThis.keylane.decodeDataText(reply.body);
      if (typeof decoded !== "string") throw new Error("Invalid desktop reply");
      return JSON.parse(decoded);
    }
    const AI = Object.freeze({
      Model: \#(MacOSReviewedAIModels.javascript),
      async ask(prompt, options = {}) {
        if (typeof prompt !== "string" || prompt.length === 0 || prompt.length > 4096 || prompt.includes("\0") ||
            options == null || typeof options !== "object" || Array.isArray(options) ||
            Object.keys(options).some(key => key !== "signal" && key !== "model"))
          throw new TypeError("Unsupported reviewed AI request");
        const explicitModel = "model" in options;
        const modelSelector = explicitModel ? options.model : undefined;
        if (explicitModel && (typeof modelSelector !== "string" || !/^[!-~]{1,128}$/.test(modelSelector)))
          throw new Error("Reviewed AI model unavailable");
        const reply = await requestData({ prompt, modelSelector }, [options.signal], { capability: "ai.ask" }, "aiAsk");
        const text = globalThis.keylane.decodeDataText(reply.body);
        if (typeof text !== "string") throw new Error("Invalid reviewed AI answer");
        return text;
      },
    });
    async function __keylaneReadSelectedFile(path, textual) {
      const reply = await requestData({ method: "readFile", url: path }, [], { capability: "files.selection.read" });
      if (textual) return globalThis.keylane.decodeDataText(reply.body);
      const bytes = globalThis.keylane.decodeDataBytes(reply.body);
      if (!Array.isArray(bytes)) throw new Error("Invalid file reply");
      return Uint8Array.from(bytes);
    }
    const getSelectedFinderItems = () => desktopRead("selectedFinderItems", "desktop.finder.selection");
    const getSelectedText = () => desktopRead("selectedText", "desktop.selection.read");
    const getFrontmostApplication = () => desktopRead("frontmostApplication", "desktop.applications.read");
    const getApplications = path => desktopRead("applications", "desktop.applications.read", path);
    const getDefaultApplication = path => desktopRead("defaultApplication", "desktop.applications.read", path);
    const BrowserExtension = Object.freeze({
      getTabs: () => desktopRead("browserTabs", "browser.tabs.approved.read", "{}", true),
      async getContent(options = {}) {
        if (options.cssSelector != null || (options.format != null && options.format !== "text"))
          throw new TypeError("Only approved plain text is supported");
        return await desktopRead("browserText", "browser.document.text.read",
          JSON.stringify({ tabId: options.tabId, format: "text" }), true);
      },
    });
    const windowWrite = "desktop.windows.write";
    const reviewedWindow = window => grants.has(windowWrite) ? window :
      { ...window, positionable: false, resizable: false, fullScreenSettable: false };
    const WindowManagement = Object.freeze({
      async getActiveWindow() { return reviewedWindow(await desktopRead("query", "desktop.windows.active.read", "activeWindow", true)); },
      async getWindowsOnActiveDesktop() { return (await desktopRead("query", "desktop.windows.visible.read", "visibleWindows", true)).map(reviewedWindow); },
      async setWindowBounds(options) { await desktopRead("setWindowBounds", windowWrite, JSON.stringify(options), true); },
    });
    \#(MacOSReviewedClipboard.javascript(for: profile))
    const Clipboard = Object.freeze({
      async read(options) {
        const offset = typeof options === "number" ? options : options?.offset ?? 0;
        if (!Number.isInteger(offset) || offset < 0 || offset > 5) throw new RangeError("Invalid clipboard history offset");
        if (offset !== 0) return desktopRead("clipboardHistory", "clipboard.history.read", String(offset), true);
        return desktopRead("clipboard", "clipboard.read");
      },
      \#(profile.usesTinycastClipboard ? MacOSReviewedClipboard.tinycastReadText : "async readText(offset = 0) { return (await Clipboard.read(offset)).text; }"),
      async copy(content, options) { await desktopRead("operation", "clipboard.write", clipboardPayload("copy", content, options), true); },
      async paste(content, options) { await desktopRead("operation", "clipboard.paste", clipboardPayload("paste", content, options), true); },
      async clear() { await desktopOperation("clear", "clipboard.clear"); },
    });
    const copyTextToClipboard = Clipboard.copy;
    const pasteText = Clipboard.paste;
    const clearClipboard = Clipboard.clear;
    async function desktopOperation(kind, capability, payload) {
      await desktopRead("operation", capability, JSON.stringify({ kind, ...payload }), true);
    }
    async function open(target, application) {
      const app = typeof application === "object" ? application?.bundleId : application;
      const web = typeof target === "string" && /^https?:/i.test(target) && app == null;
      await desktopOperation(web ? "browser" : "open", web ? "desktop.web.open" : "files.selection.open", { target, application: app });
    }
    async function showInFinder(target) {
      if (typeof target !== "string" || !/^\/selection\/[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(target))
        throw new TypeError("Choose a selected file");
      await desktopOperation("reveal", "files.selection.open", { target });
    }
    async function trash(target) {
      const targets = Array.isArray(target) ? target : [target];
      if (targets.length < 1 || targets.length > 8 || new Set(targets).size !== targets.length ||
          !targets.every(path => typeof path === "string" && /^\/selection\/[0-9a-f-]{36}$/i.test(path))) {
        throw new TypeError("Choose up to eight distinct selected files");
      }
      const outcome = await desktopRead("trash", "files.selection.trash", JSON.stringify(targets), true);
      if (outcome.status !== "success") throw new Error("Trash moved " + (Number(outcome.moved) || 0) + " of " + targets.length + " items");
    }
    const nativeAction = (title, perform) => ({ title: label = title, ...props }) =>
      h(Action, { ...props, title: label, onAction: () => perform(props) });
    Action.Paste = ({ content, onPaste, title, icon, ...props }) => {
      const onAction = async () => {
        try { await Clipboard.paste(content); }
        catch {
          if (grants.has("feedback.toast"))
            await showToast({ style: Toast.Style.Failure, title: "Could Not Paste in Active App" });
          return;
        }
        await onPaste?.(content);
      };
      return h(Action, { ...props, title: title ?? "Paste in Active App", icon: icon ?? "copy-clipboard-16", onAction });
    };
    Action.Open = nativeAction("Open", async props => {
      await open(props.target, props.application);
      if (grants.has("navigation.close")) await closeMainWindow();
      await props.onOpen?.(props.target);
    });
    Action.OpenInBrowser = nativeAction("Open in Browser", async props => {
      await desktopOperation("browser", "desktop.web.open", { target: props.url });
      if (grants.has("navigation.close")) await closeMainWindow();
      await props.onOpen?.(props.url);
    });
    Action.OpenWith = nativeAction("Open With", async props => {
      const path = props.path ?? props.target;
      await desktopOperation("openWith", "files.selection.open", { target: path }); await props.onOpen?.(path);
    });
    Action.ShowInFinder = nativeAction("Show in Finder", async props => {
      await showInFinder(props.path);
      if (grants.has("navigation.close")) await closeMainWindow();
      await props.onShow?.(props.path);
    });
    Action.ToggleQuickLook = ({ title = "Quick Look", ...props }) => h("toggle-preview", { ...props, title });
    Action.Trash = nativeAction("Move to Trash", async props => {
      const paths = props.paths ?? props.path;
      await trash(paths);
      await props.onTrash?.(paths);
    });
    const createQuicklink = nativeAction("Create Quicklink", async ({ quicklink }) => {
      const application = quicklink?.application;
      const applicationID = typeof application === "object" ? application?.bundleId : application;
      await desktopRead("createQuicklink", "launcher.quicklink.draft",
        JSON.stringify({ name: quicklink?.name, link: quicklink?.link, applicationID }), true);
    });
    const createSnippet = nativeAction("Create Snippet", async ({ snippet }) => {
      await desktopRead("createSnippet", "launcher.snippet.draft",
        JSON.stringify({ name: snippet?.name, text: snippet?.text, keyword: snippet?.keyword }), true);
    });
    Action.CreateQuicklink = props => grants.has("launcher.quicklink.draft") ? createQuicklink(props) : null;
    Action.CreateSnippet = props => grants.has("launcher.snippet.draft") ? createSnippet(props) : null;
    function remoteMCPDeclaration(server) {
      if (server == null || typeof server !== "object" || Array.isArray(server) || server.transport !== "sse" ||
          Object.keys(server).some(key => !["name", "description", "transport", "url", "icon"].includes(key))) return null;
      const { name, description, transport, url } = server;
      if (typeof name !== "string" || typeof url !== "string" ||
          (description != null && typeof description !== "string")) return null;
      return { name, description: description ?? undefined, transport, url };
    }
    const installMCPServer = nativeAction("Install MCP Server", async ({ server }) => {
      const draft = remoteMCPDeclaration(server);
      if (!draft) throw new TypeError("Only an HTTPS MCP declaration without credentials is supported");
      await desktopRead("installMCPServer", "launcher.mcp.draft", JSON.stringify(draft), true);
    });
    Action.InstallMCPServer = props => grants.has("launcher.mcp.draft") && remoteMCPDeclaration(props.server)
      ? installMCPServer(props) : null;
    Action.SubmitForm = ({ onSubmit, title, ...props }) => h("submit-form", { ...props, title: title ?? "Submit Form", onSubmit });
    Action.PickDate = props => h(ActionDate, props);
    const ActionPanel = ({ children, ...props }) => h("panel", props, children);
    ActionPanel.Item = Action;
    ActionPanel.Section = ({ children, ...props }) => h("section", props, children);
    ActionPanel.Submenu = ({ children, ...props }) => h("submenu", props, children);
    \#(MacOSReviewedRaycastListAdapter.source)
    \#(MacOSReviewedRaycastFormAdapter.source)
    \#(MacOSReviewedMenuAdapter.source)
    \#(MacOSReviewedCommandLifecycle.javascript)
    const host = globalThis.__keylaneInvocation ?? {};
    delete globalThis.__keylaneInvocation;
    const context = host.context == null ? undefined : JSON.parse(host.context);
    const launchProps = Object.freeze({ arguments: Object.freeze(host.arguments ?? {}), launchType: host.type ?? "userInitiated",
      launchContext: context, fallbackText: host.fallbackText });
    const environment = Object.freeze({ ...host.identity, commandName: host.identity?.entryPointName,
      entryPointMode: host.mode ?? "view", commandMode: host.mode ?? "view", entryPointType: "command",
      theme: host.identity?.appearance, raycastVersion: \#(profile.environmentDisplay(view: true).version),\#(profile.environmentDisplay(view: true).size)
      assetsPath: typeof globalThis.keylane.readAsset === "function" ? "/assets" : undefined,
      supportPath: typeof globalThis.keylane.readSupport === "function" ? "/support" : undefined,
      launchType: launchProps.launchType, launchContext: context, isDevelopment: false,
      canAccess(api) {
        if (api === captureException) return diagnosticsAllowed;
        if (api === AI) return grants.has("ai.ask");
        if (api === WindowManagement) return grants.has("desktop.windows.active.read") && grants.has("desktop.windows.visible.read");
        if (api === WindowManagement.setWindowBounds) return grants.has(windowWrite);
        if (api === WindowManagement.getActiveWindow) return grants.has("desktop.windows.active.read");
        if (api === WindowManagement.getWindowsOnActiveDesktop) return grants.has("desktop.windows.visible.read");
        return false;
      } });
    function getPreferenceValues() {
      if (!grants.has("preferences.read")) throw new Error("Preferences are unavailable");
      return JSON.parse(host.preferencesJSON ?? "{}");
    }
    async function openExtensionPreferences() { effect("preferences.open", "openPreferences", "extension"); }
    async function openCommandPreferences() { effect("preferences.open", "openPreferences", "command"); }
    const { launchCommand, updateCommandMetadata } = reviewedLifecycle((kind, value) =>
      effect(kind === "launchCommand" ? "command.launch" : "command.metadata", kind, value), host.identity);
    Action.PickDate.Type = DateType;
    Action.PickDate.isFullDay = isFullDay;
    function confirmAlert(options) {
      if (alert) throw new Error("Unsupported confirmation");
      return new Promise(resolve => { alert = { options: { ...options }, resolve }; });
    }
    class Toast {
      static Style = Object.freeze({ Success: "SUCCESS", Failure: "FAILURE", Animated: "ANIMATED" });
      constructor(options) {
        Object.assign(this, { style: Toast.Style.Success }, options);
      }
      async show() { toast = this; return this; }
      async hide() { if (toast === this) toast = undefined; }
    }
    const PopToRootType = Object.freeze({ Default: "default", Immediate: "immediate", Suspended: "suspended" });
    const effects = [];
    function effect(capability, kind, value) {
      if (!grants.has(capability)) throw new Error("Unavailable host capability");
      if (effects.length >= 8) throw new Error("Host effect budget exceeded");
      effects.push({ kind, value });
    }
    function fields(options, keys) {
      if (options === undefined) return {};
      if (options === null || typeof options !== "object" || Array.isArray(options)
          || Object.keys(options).some(key => !keys.includes(key))) throw new TypeError("Invalid options");
      return options;
    }
    const bool = value => {
      if (typeof value !== "boolean") throw new TypeError("Expected boolean");
      return String(value);
    };
    function closeOptions(options) {
      const { clearRootSearch = false, popToRootType = "default" } = fields(options, ["clearRootSearch", "popToRootType"]);
      if (!Object.values(PopToRootType).includes(popToRootType)) throw new TypeError("Invalid return mode");
      return { clearRootSearch: bool(clearRootSearch), popToRootType };
    }
    async function closeMainWindow(options) {
      const { clearRootSearch, popToRootType } = \#(profile.closeWindowOptionsExpression);
      effect("navigation.close", "close", popToRootType === "default" ? clearRootSearch : popToRootType + ":" + clearRootSearch);
    }
    async function clearSearchBar(options) {
      const { forceScrollToTop = true } = fields(options, ["forceScrollToTop"]);
      effect("navigation.clearSearch", "clearSearch", bool(forceScrollToTop));
    }
    async function popToRoot(options) {
      const { clearSearchBar = true } = fields(options, ["clearSearchBar"]);
      effect("navigation.popToRoot", "popToRoot", bool(clearSearchBar));
    }
    let nextHUDID = 1;
    async function showHUD(title, options) {
      const { clearRootSearch, popToRootType } = closeOptions(options);
      if (typeof title !== "string" || !title || !grants.has("feedback.toast")) throw new Error("Unavailable HUD");
      if (clearRootSearch === "true" || popToRootType !== "default") {
        await closeMainWindow({ clearRootSearch: clearRootSearch === "true", popToRootType });
      }
      effect("feedback.toast", "toast", JSON.stringify({ operation: "hud", id: nextHUDID++, title, style: "SUCCESS" }));
    }
    async function showToast(options, legacyTitle, legacyMessage) {
      const result = new Toast(typeof options === "string"
        ? { style: options, title: legacyTitle, message: legacyMessage } : options);
      await result.show();
      return result;
    }
    const useActionPanel = () => {
      const current = React.useContext(Page);
      return React.useMemo(() => ({
        update(node) {
          if (node != null && !React.isValidElement(node)) throw new Error("Invalid ActionPanel");
          if (stack[stack.length - 1]?.id !== current) return;
          if (node == null) panels.delete(current);
          else panels.set(current, node);
          update();
        },
      }), [current]);
    };
    function bind(id, fn) {
      if (typeof fn === "function") handlers.set(id, fn);
    }

    function actions(parent, prefix, depth = 0, group = 0, registry = { next: 0 }, quickLookPath, sectionTitle) {
      if (depth > 3) throw new Error("Action nesting limit");
      if (parent.children.length > 32) throw new Error("Action limit");
      return parent.children.flatMap((item, index) => {
        if (item.hidden) return [];
        const id = prefix + "-" + index;
        if (item.type === "section") return actions(item, id, depth + 1, ++registry.next, registry, quickLookPath, item.props.title);
        const { title, style, shortcut, onAction, onSearchTextChange } = item.props;
        const data = { id, title, copyAction: copyHandlers.has(onAction) || undefined, style: style ?? "regular", shortcut: shortcut?.macOS ?? shortcut, group, sectionTitle, icon: artwork(item.props.icon) };
        if (item.type === "submenu") {
          const searchable = typeof onSearchTextChange === "function";
          if (searchable) bind("search:" + id, onSearchTextChange);
          const opensSubmenu = typeof item.props.onOpen === "function";
          if (opensSubmenu) bind("submenuOpen:" + id, item.props.onOpen);
          return [{ ...data, children: actions(item, id, depth + 1, 0, { next: 0 }, quickLookPath), searchable,
            filtering: item.props.filtering == null ? !searchable : item.props.filtering !== false,
            throttle: item.props.throttle === true,
            opensSubmenu: opensSubmenu || undefined, isLoading: item.props.isLoading === true || undefined }];
        }
        if (item.type === "submit-form") {
          if (!activeFields) {
            bind(id, () => item.props.onSubmit?.({}));
            return [data];
          }
          bind("submit:" + id, value => submitForm(item.props.onSubmit, value));
          return [{ ...data, submitsForm: true }];
        }
        if (item.type === "pick-date") {
          const date = dateSchema(item.props);
          bind("pick:" + id, value => onChangeDate(item, date, value));
          return [{ ...data, date }];
        }
        if (item.type === "toggle-preview") {
          const target = quickLookPath ?? item.props.path;
          if (!grants.has("files.selection.open") || typeof target !== "string" || !target.startsWith("/selection/")) return [];
          bind(id, () => desktop("preview", { target }));
          return [data];
        }
        if (item.type !== "action") throw new Error("Unsupported action node");
        bind(id, onAction);
        return [data];
      });
    }

    const requestedData = new Map();
    const dataRequests = [];
    let dataSequence = 0;
    // Session-local observations only. This grants neither file access nor
    // permission to repeat a query. The broker checks each request separately.
    const queriedDatabases = new Set();
    if (typeof initialDatabaseAlias === "string") queriedDatabases.add(initialDatabaseAlias);
    function __keylaneHasQueriedDatabase(name) {
      return queriedDatabases.has(name);
    }
    function requestData(request, signals, desktop, streamKind) {
      const kind = streamKind ?? (desktop?.interactive ? "interaction" : desktop ? "desktop" : "fetch");
      const capability = desktop?.capability ?? (kind === "streamRead" || ["GET", "HEAD", "OPTIONS"].includes(request.method) ? "data.http.read" : "data.http.write");
      if (!(kind === "fetch" && globalThis.keylane?.trialFetch === true) && (!grants.has(capability) || (!desktop && Object.hasOwn(request.headers ?? {}, "authorization") &&
          !grants.has("data.http.authenticate")))) return Promise.reject(new Error("Reviewed request access was not granted"));
      const active = [...new Set(signals.filter(Boolean))];
      const aborted = active.find(signal => signal.aborted);
      if (aborted) return Promise.reject(aborted.reason ?? new Error("Operation aborted"));
      if (requestedData.size >= 4 || dataSequence >= 64 || dataRequests.length >= 8) {
        return Promise.reject(new RangeError("Reviewed HTTP request limit"));
      }
      return new Promise((resolve, reject) => {
        const id = ++dataSequence;
        const clear = () => active.forEach(signal => signal.removeEventListener("abort", abort));
        const abort = () => { const signal = active.find(item => item.aborted); if (signal) retire(signal.reason); };
        function retire(reason) {
          if (!requestedData.delete(id)) return;
          clear();
          const queued = dataRequests.findIndex(command => command.id === id && command.kind === kind);
          if (queued !== -1) dataRequests.splice(queued, 1);
          else dataRequests.push({ kind: "cancel", id });
          reject(reason ?? Object.assign(new Error("Operation aborted"), { name: "AbortError" }));
        }
        for (const signal of active) signal.addEventListener("abort", abort);
        const database = kind === "sqlite" && virtualSQLiteEnabled && typeof request.url === "string" &&
          !request.url.startsWith("/selection/") ? request.url : undefined;
        requestedData.set(id, { resolve, reject, clear, kind, retire, database, page: desktop ? stack.at(-1)?.id : undefined });
        dataRequests.push({ kind, id, ...request });
      });
    }
    """# + MacOSReviewedRaycastDataAPI.httpPrimitives + #"""
    """# + MacOSReviewedFetchInstaller.source + #"""
    if (globalThis.keylane?.trialFetch === true) HTTPHeaders.push("x-api-key", "api-key");
    if ((host.mode === "view" || host.mode === "menu-bar") && typeof globalThis.fetch === "undefined") installReviewedFetch();
    if (grants.has("data.http.read") && grants.has("data.http.write")) {
      globalThis.__keylaneUnixHTTP = ({ socketPath, url, method, headers, body }, signal) =>
        requestData({ socketPath, url, method, headers, body }, [signal], undefined, "unixHTTP");
      globalThis.__keylaneResolveLocal = async name => {
        const reply = await requestData({ url: name }, [], undefined, "localName");
        return JSON.parse(new TextDecoder().decode(decodeFetchBytes(reply.body)));
      };
    }
    if (grants.has("data.http.read") && grants.has("data.http.write") && typeof globalThis.WebSocket === "undefined") {
      const socketRequest = async socket => {
        const reply = await requestData({ socket }, [], undefined, "socket");
        return JSON.parse(new TextDecoder().decode(decodeFetchBytes(reply.body)));
      };
    """# + MacOSReviewedWebSocket.source + #"""
      globalThis.WebSocket = GuestWebSocket;
    }
    function decodeFetchBytes(input) {
      if (typeof input !== "string" || input.length > 4 * 1024 * 1024 || input.length % 4 !== 0 ||
          !/^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/u.test(input)) throw new TypeError("Invalid response body");
      const n = input.length / 4 * 3 - (input.endsWith("==") ? 2 : input.endsWith("=") ? 1 : 0);
      if (n > 1024 * 1024) throw new RangeError("HTTP response body limit exceeded");
      const out = new Uint8Array(n);
      for (let i = 0, j = 0; i < input.length; i += 4) {
        const x = (httpBase64Alphabet.indexOf(input[i]) << 18) | (httpBase64Alphabet.indexOf(input[i+1]) << 12) |
          (Math.max(0,httpBase64Alphabet.indexOf(input[i+2])) << 6) | Math.max(0,httpBase64Alphabet.indexOf(input[i+3]));
        if (j < n) out[j++] = x >> 16; if (j < n) out[j++] = x >> 8; if (j < n) out[j++] = x;
      }
      return out;
    }
    function retireAIRequests(page) {
      for (const pending of requestedData.values()) {
        if (pending.kind === "aiAsk" && pending.page === page) pending.retire();
      }
    }
    function closeDataStream(id) {
      if (Number.isInteger(id) && id > 0 && id <= dataSequence && dataRequests.length < 8) {
        dataRequests.push({ kind: "streamClose", id });
      }
    }
    function receiveData(value) {
      const pending = requestedData.get(value.id);
      if (!pending) return; // An abort may have won the race.
      requestedData.delete(value.id);
      pending.clear();
      const retired = pending.page != null && pending.page !== stack.at(-1)?.id;
      if (pending.database !== undefined) {
        if (!retired && !value.error && value.url === "sqlite") queriedDatabases.add(pending.database);
        else queriedDatabases.delete(pending.database);
      }
      if (retired) pending.reject(new Error("Desktop request page retired"));
      else if (value.error) pending.reject(new Error("Reviewed data request failed: " + value.error));
      else pending.resolve(value);
    }

    function onChangeDate(item, date, value) { return item.props.onChange?.(dateFrom(value, date)); }
    const afterProjection = [];
    function snapshot() {
      if (error) throw error;
      const current = tree.children.find(page => page.props.active);
      const page = current?.children[0];
      const isMenu = host.mode === "menu-bar";
      const waiting = fallback || isPending(current?.props.id);
      if ((!page && !waiting && stack.length && !isMenu) || (page &&
          (!(isMenu ? ["menu"] : ["detail", "list", "grid", "form"]).includes(page.type) || current.children.length > (isMenu ? 1 : 2))))
        throw new Error("Expected one reviewed page");
      handlers = new Map();
      afterProjection.length = 0;
      const projected = ["list", "grid"].includes(page?.type) ? listProjection(page, current.props.id, stack.length - 1) : undefined;
      activeFields = undefined;
      const form = page?.type === "form" ? formProjection(page, current.props.id) : undefined;
      const menu = isMenu ? menuProjection(page) : undefined;
      const doc = page?.type === "detail" ? document(page, "doc-tag") : undefined;
      const panel = current?.children[1] ?? projected?.activePanel ?? form?.panel ??
        (doc && separate(page, ["panel", "metadata"]).get("panel"));
      if (panel && panel.type !== "panel") throw new Error("Invalid ActionPanel");
      const toastAction = (id, action) => {
        if (!action) return undefined;
        const owner = toast;
        const { onAction, shortcut } = action;
        if (typeof onAction !== "function") throw new TypeError("Missing toast action handler");
        bind(id, () => toast === owner ? onAction(owner) : undefined);
        return { id, title: action.title, shortcut: shortcut?.macOS ?? shortcut,
          style: action.style === "destructive" ? "destructive" : "regular" };
      };
      return {
        markdown: doc?.markdown ?? "", metadata: doc?.metadata, menu, list: projected?.list, form: form?.form, pageID: current?.props.id,
        navigationTitle: page?.props.navigationTitle,
        isLoading: (isMenu && [...requestedData.values()].some(pending => pending.kind === "fetch")) ||
          (page?.props.isLoading ?? (!page && !!waiting)),
        depth: Math.max(0, stack.length - 1),
        actions: panel ? actions(panel, "a", 0, 0, { next: 0 }, projected?.quickLookPath) : [],
        confirmation: alert && { title: alert.options.title, message: alert.options.message,
          acceptTitle: alert.options.primaryAction?.title ?? "OK", cancelTitle: alert.options.dismissAction?.title,
          destructive: alert.options.primaryAction?.style === "destructive", icon: artwork(alert.options.icon),
          rememberUserChoice: alert.options.rememberUserChoice === true },
        toast: toast && { title: toast.title, message: toast.message, style: String(toast.style).toLowerCase(),
          primary: toastAction("toast-primary", toast.primaryAction),
          secondary: toastAction("toast-secondary", toast.secondaryAction) },
      };
    }

    async function settle() {
      // Allow chained resolved promises and React commits before projecting the
      // next frame. Unresolved promises (e.g. confirmation) never block input.
      for (let pass = 0; pass < 4; pass++) {
        for (let turn = 0; turn < 8; turn++) {
          await Promise.resolve();
          renderer.flushSyncWork();
          renderer.flushPassiveEffects();
          const callbacks = [...scheduled.entries()];
          for (const [id, run] of callbacks) if (scheduled.delete(id)) run();
        }
        const value = snapshot();
        // Nested async callbacks can settle after the first eight microtask
        // turns (for example Promise.all of two broker replies). Drain the
        // existing bounded budget before publishing; never wait for I/O here.
        if (!afterProjection.length) {
          if (pass < 3) continue;
          const receipt = copyActionReceipt;
          copyActionReceipt = undefined;
          return { ...value, copyActionReceipt: receipt,
            exceptionCategories: takeExceptionCategories(),
            effects: effects.length ? effects.splice(0) : undefined,
            dataRequests: dataRequests.length ? dataRequests.splice(0) : undefined,
            timerOps: timerOps.length ? timerOps.splice(0) : undefined };
        }
        renderer.flushSyncFromReconciler(() => afterProjection.forEach(run => observe(run())));
      }
      throw new Error("Unstable list selection");
    }
    function start(Command) {
      if (entryStarted || stack.length) return settle();
      if (typeof Command !== "function") throw new Error("Missing view default export");
      entryStarted = true;
      // Root commands and JSX children share the same hook-preserving bridge.
      // An explicit render replaces the root and retires its outstanding result.
      fallback = Command.constructor?.name === "AsyncFunction";
      render(h(Command, launchProps));
      return settle();
    }
    function onEvent(event) {
      renderer.flushSyncFromReconciler(() => {
        if (event.kind === "timer") {
          if (!timersEnabled || !guestTimers.has(Number(event.actionID))) throw new Error("Invalid timer event");
          const id = Number(event.actionID), item = guestTimers.get(id);
          if (!item.repeat) guestTimers.delete(id);
          try { observeTimer(item.receiver.callback(...item.receiver.args)); }
          catch { reportTimerFailure(); }
          finally { if (item.repeat && guestTimers.has(id)) { if (timerOps.length >= 64) throw new Error("Timer queue full"); timerOps.push({id, delay:item.ms}); } }
        }
        else if (event.kind === "data") receiveData(event.data);
        else if (event.kind === "back") navigation.pop();
        else if (event.kind === "confirm" || event.kind === "dismiss") {
          if (!alert) throw new Error("No pending confirmation");
          const pending = alert;
          alert = undefined;
          const accepted = event.kind === "confirm";
          observe((accepted ? pending.options.primaryAction : pending.options.dismissAction)?.onAction?.());
          pending.resolve(accepted);
        } else if (["listSelect", "listQuery", "listDropdown", "listDropdownQuery", "listMore"].includes(event.kind)) {
          observe(handlers.get(event.kind)?.(event.query ?? event.actionID));
        } else if (["formEdit", "formBlur", "formFocus"].includes(event.kind)) {
          const prefix = { formEdit: "edit:", formBlur: "blur:", formFocus: "focus:" }[event.kind];
          observe(handlers.get(prefix + event.actionID)?.(event.values[event.actionID]));
        } else if (event.kind === "formSubmit" || event.kind === "pickDate") {
          observe(handlers.get((event.kind === "formSubmit" ? "submit:" : "pick:") + event.actionID)?.(
            event.kind === "formSubmit" ? event.values : event.values.date));
        } else if (event.kind === "menuAction" || event.kind === "menuRightClick") {
          observe(handlers.get("menu:" + event.actionID)?.({ type: event.kind === "menuRightClick" ? "right-click" : "left-click" }));
        } else if (event.kind === "tag") {
          observe(handlers.get("tag:" + event.actionID)?.());
        } else if (event.kind === "search") {
          observe(handlers.get("search:" + event.actionID)?.(event.query));
        } else if (event.kind === "submenuOpen") {
          observe(handlers.get("submenuOpen:" + event.actionID)?.());
        } else if (event.kind === "action" || event.kind === "toastAction") {
          if (event.kind === "action") userActionPage = stack.at(-1)?.id;
          try { observe(handlers.get(event.actionID)?.()); }
          finally { userActionPage = undefined; }
        } else throw new Error("Unknown view event");
      });
      return settle();
    }
    module.exports = { AI, captureException, __keylaneReadSelectedFile, __keylaneHasQueriedDatabase, __keylaneIsSelectedDirectory, __keylaneSelectedLinkInfo, getSelectedFinderItems, getSelectedText, getFrontmostApplication, getApplications, getDefaultApplication, WindowManagement, BrowserExtension, Clipboard, copyTextToClipboard, pasteText, clearClipboard, open, showInFinder, trash, Action, ActionPanel, Detail, List, Grid, Form, MenuBarExtra, environment, launchCommand, updateCommandMetadata, getPreferenceValues, openExtensionPreferences, openCommandPreferences, SubmitFormAction: Action.SubmitForm,
      FormCheckbox: Form.Checkbox, FormDatePicker: Form.DatePicker, FormDropdown: Form.Dropdown,
      FormDropdownItem: Form.Dropdown.Item, FormDropdownSection: Form.Dropdown.Section,
      FormSeparator: Form.Separator, FormTagPicker: Form.TagPicker, FormTagPickerItem: Form.TagPicker.Item,
      FormTextArea: Form.TextArea, FormTextField: Form.TextField, ListItem: List.Item, ListSection: List.Section, ActionPanelItem: Action, ActionPanelSection: ActionPanel.Section,
      ActionPanelSubmenu: ActionPanel.Submenu, PushAction: Action.Push, confirmAlert, Toast, ToastStyle: Toast.Style, showToast, render,
      PopToRootType, showHUD, closeMainWindow, clearSearchBar, popToRoot,
      Navigation, useNavigation, useActionPanel, useId: React.useId, requestData, closeDataStream, virtualSQLiteEnabled,
      oauthAuthorize: host.mode === "view" ? url => desktopRead("oauthAuthorize", "oauth.authorize", url, true) : undefined,
      useAIPage: () => React.useContext(Page), isAIAvailable: () => grants.has("ai.ask"),
      isAIAction: page => page !== undefined && page === userActionPage && page === stack.at(-1)?.id,
      start, onEvent };
    """#
    }
}
