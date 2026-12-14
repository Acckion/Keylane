import Foundation

extension MacOSNodeSemantics {
    // The helper console is scoped to a single JS context. No exception text
    // enters the category-only diagnostics channel or the unified log.
    var exceptionConsole: String {
        guard usesTinycastHostSemantics else { return "" }
        return #"""
        try {
          const detail = exception instanceof Error ? (exception.stack || exception.message) : String(exception);
          globalThis.console?.error(String(detail));
        } catch { /* A throwing accessor must not break the extension. */ }
        """#
    }

    // Only the trial projects installation roots from the launch identity. File operations
    // still require their own runner bridges, even for the trial profile.
    func assetsPathExpression(view: Bool) -> String {
        usesTinycastHostSemantics ? #"\#(view ? "host.identity?" : "invocation").assetsPath ?? "/assets""# : #"typeof globalThis.keylane.readAsset === "function" ? "/assets" : undefined"#
    }

    func supportPathExpression(view: Bool) -> String {
        usesTinycastHostSemantics ? #"\#(view ? "host.identity?" : "invocation").supportPath ?? "/support""# : #"typeof globalThis.keylane.readSupport === "function" ? "/support" : undefined"#
    }
}

/// App-owned import adapter for reviewed no-view Raycast commands.
/// Every effect still goes through the signed runner and its capability ticket.
package enum MacOSReviewedRaycastAPI {
    package static let files = files(for: .node)

    static func files(for profile: MacOSNodeSemantics) -> [RaycastStoreBuildProject.File] {
        [
            .init(path: "node_modules/@raycast/api/package.json",
                  body: Data(#"{"name":"@raycast/api","type":"module","main":"index.js"}"#.utf8)),
            .init(path: "node_modules/@raycast/api/index.js", body: Data(([MacOSReviewedRaycastValues.source(for: profile), MacOSReviewedRaycastCache.source(for: profile), MacOSReviewedRaycastLocalStorage.source, source(for: profile)].joined(separator: "\n")).utf8)),
            .init(path: "node_modules/@raycast/utils/package.json",
                  body: Data(#"{"name":"@raycast/utils","type":"module","main":"index.js"}"#.utf8)),
            .init(path: "node_modules/@raycast/utils/index.js", body: Data(([utilsSource, deeplinkSource, MacOSReviewedRaycastUtilityCache.source, MacOSReviewedRaycastDataAPI.source].joined(separator: "\n")).utf8))
        ]
    }

    private static let utilsSource = #"""
    import { Color, environment, showToast, ToastStyle } from "@raycast/api";

    export const FormValidation = Object.freeze({ Required: "required" });

    function base64URL(bytes) {
      const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
      let encoded = "";
      for (let index = 0; index < bytes.length; index += 3) {
        const first = bytes[index], second = bytes[index + 1] ?? 0, third = bytes[index + 2] ?? 0;
        encoded += alphabet[first >> 2] + alphabet[((first & 3) << 4) | (second >> 4)];
        if (index + 1 < bytes.length) encoded += alphabet[((second & 15) << 2) | (third >> 6)];
        if (index + 2 < bytes.length) encoded += alphabet[third & 63];
      }
      return encoded;
    }

    const palette = ["#965575", "#9a473d", "#9a682c", "#537a40", "#217c73", "#416da2", "#655cab", "#8353a1"];
    const standardColors = new Map([
      ["raycast-blue", "#4387f5"], ["raycast-green", "#43ad65"], ["raycast-magenta", "#d84fc5"],
      ["raycast-orange", "#f28a32"], ["raycast-purple", "#9661dc"], ["raycast-red", "#ff6363"],
      ["raycast-yellow", "#f4bc36"], ["black", "#000000"], ["white", "#ffffff"],
    ]);

    const imagePrefix = "data:image/svg+xml,";
    const graphemes = typeof Intl.Segmenter === "function"
      ? new Intl.Segmenter(undefined, { granularity: "grapheme" }) : undefined;

    function utilityAsset(descriptor) {
      const payload = base64URL(new TextEncoder().encode(JSON.stringify(descriptor)));
      const body = descriptor.kind === "avatar" ? avatarMarkup(descriptor) : progressMarkup(descriptor);
      return imagePrefix + encodeURIComponent(
        `<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100" viewBox="0 0 100 100" data-keylane-icon="${payload}">${body}</svg>`,
      );
    }

    function resolveColor(value, fallback) {
      const dark = environment.appearance !== "light";
      if (value === Color.Brown) return (dark ? Color.Brown.dark : Color.Brown.light).toLowerCase();
      if (typeof value !== "string") return fallback;
      const color = value.trim().toLowerCase();
      if (color === Color.PrimaryText) return dark ? "#ffffff" : "#000000";
      if (color === Color.SecondaryText) return dark ? "#a8a8ae" : "#606069";
      if (standardColors.has(color)) return standardColors.get(color);
      const digits = color.match(/^#?([a-f0-9]{3,4}|[a-f0-9]{6}|[a-f0-9]{8})$/)?.[1];
      if (!digits) return fallback;
      return "#" + (digits.length <= 4 ? [...digits].map((digit) => digit.repeat(2)).join("") : digits);
    }

    function mixedColor(color, target, amount) {
      const channels = [1, 3, 5].map((index) => parseInt(color.slice(index, index + 2), 16));
      const rgb = channels.map((channel) => Math.round(channel + (target - channel) * amount).toString(16).padStart(2, "0")).join("");
      return "#" + rgb + color.slice(7);
    }

    function firstCharacter(word) {
      const first = graphemes?.segment(word)[Symbol.iterator]().next().value?.segment ?? ([...word][0] ?? "");
      const initial = first.toUpperCase().replace(/\p{Cc}/gu, "");
      // Keep the complete initial within the native descriptor's two-initial budget.
      return new TextEncoder().encode(initial).length <= 16 ? initial : ([...initial][0] ?? "");
    }

    function initialsFor(name) {
      const words = name.toWellFormed().trim().split(/\s+/).filter(Boolean);
      if (words.length === 0) return "";
      const first = firstCharacter(words[0]);
      const last = words.length === 1 ? "" : firstCharacter(words[words.length - 1]);
      return first + last;
    }

    function avatarColor(initials) {
      let hash = 0;
      for (const char of initials) hash = (Math.imul(hash, 31) + char.codePointAt(0)) >>> 0;
      return palette[hash % palette.length];
    }

    function escapeText(text) {
      return text.replace(/[&<>]/g, (character) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" })[character]);
    }

    export function getAvatarIcon(name, options = {}) {
      const initials = initialsFor(name);
      const background = resolveColor(options?.background, avatarColor(initials));
      const light = options?.gradient === false ? background : mixedColor(background, 255, 0.2);
      const dark = options?.gradient === false ? background : mixedColor(background, 0, 0.18);
      return utilityAsset({ kind: "avatar", initials, startColor: light, endColor: dark });
    }

    function avatarMarkup({ initials, startColor: light, endColor: dark }) {
      const fill = light === dark ? light : "url(#avatar)";
      const gradient = light === dark ? "" : `<defs><linearGradient id="avatar" x2="0%" y2="100%"><stop stop-color="${light}"/><stop offset="100%" stop-color="${dark}"/></linearGradient></defs>`;
      const text = initials ? `<text x="50" y="50" dominant-baseline="central" text-anchor="middle" font-size="42" font-family="sans-serif" fill="#ffffff">${escapeText(initials)}</text>` : "";
      return `${gradient}<circle cx="50" cy="50" r="50" fill="${fill}"/>${text}`;
    }

    function clampedFraction(value, fallback) {
      return typeof value === "number" && Number.isFinite(value) ? Math.min(1, Math.max(0, value)) : fallback;
    }

    export function getProgressIcon(progress, color, options = {}) {
      const fraction = clampedFraction(progress, 0);
      const foreground = resolveColor(color, "#ff6363");
      const background = resolveColor(options?.background, environment.appearance === "light" ? "#000000" : "#ffffff");
      const opacity = clampedFraction(options?.backgroundOpacity, 0.1);
      return utilityAsset({ kind: "progress", fraction, foreground, background, opacity });
    }

    function progressMarkup({ fraction, foreground, background, opacity }) {
      const ring = `<circle cx="50" cy="50" r="40" fill="none" stroke-width="10"`;
      const track = fraction === 1 ? "" : `${ring} stroke="${background}" opacity="${opacity}"/>`;
      const completion = fraction === 0 ? "" : fraction === 1 ? `${ring} stroke="${foreground}"/>`
        : `${ring} stroke="${foreground}" pathLength="1" stroke-dasharray="${fraction} 1" transform="rotate(-90 50 50)"/>`;
      return track + completion;
    }

    export function showFailureToast(error, options) {
      const title = options?.title ?? "Something went wrong";
      let message = options?.message;
      if (message === undefined && typeof title === "string") {
        const encoder = new TextEncoder();
        let remainingBytes = 2048 - encoder.encode(title).length;
        message = "";
        for (const character of error instanceof Error ? error.message : String(error)) {
          remainingBytes -= encoder.encode(character).length;
          if (remainingBytes < 0) break;
          message += character;
        }
      }
      return showToast({ title, message, style: ToastStyle.Failure, primaryAction: options?.primaryAction });
    }

    """#

    static let deeplinkSource = #"""
    export const DeeplinkType = Object.freeze({ ScriptCommand: "script-command", Extension: "extension" });

    function raycastURL(path) {
      return `raycast://${path}`;
    }

    export function createScriptCommandDeeplink({ command, arguments: args }) {
      const url = raycastURL(`script-commands/${command}`);
      if (!args) return url;

      // Script commands take repeated arguments in the same order as the inputs.
      return `${url}?${args.map((arg) => `arguments=${encodeURIComponent(arg)}`).join("&")}`;
    }

    export function createExtensionDeeplink(options) {
      const external = "ownerOrAuthorName" in options && "extensionName" in options;
      const identity = external ? options : environment;
      const { ownerOrAuthorName, extensionName } = identity;
      if (!ownerOrAuthorName || !extensionName) {
        throw new Error("The extension owner and name are unavailable for this deeplink.");
      }

      const { command, launchType, arguments: args, context, fallbackText } = options;
      const url = raycastURL(`extensions/${ownerOrAuthorName}/${extensionName}/${command}`);
      const entries = [
        ["launchType", launchType],
        ["arguments", args && JSON.stringify(args)],
        ["context", context && JSON.stringify(context)],
        ["fallbackText", fallbackText],
      ];
      const query = entries.filter(([, value]) => value)
        .map(([name, value]) => `${name}=${encodeURIComponent(value)}`).join("&");
      return query ? `${url}?${query}` : url;
    }

    export function createDeeplink(options) {
      return options.type === "script-command"
        ? createScriptCommandDeeplink(options)
        : createExtensionDeeplink(options);
    }
    """#

    private static func source(for profile: MacOSNodeSemantics) -> String {
    #"""
    export const ToastStyle = Object.freeze({ Success: "SUCCESS", Failure: "FAILURE", Animated: "ANIMATED" });

    const invocation = globalThis.keylane.environment;
    const launchContext = globalThis.keylane.invocation;
    \#(MacOSReviewedCommandLifecycle.javascript(for: profile))
    export const { launchCommand, updateCommandMetadata } = reviewedLifecycle((kind, data) => {
      if (!globalThis.keylane[kind]?.(data)) throw new Error("Unavailable command capability");
    }, invocation);
    // A no-view command has no React tree or page stack.
    export function useNavigation() { return { push() {}, pop() {} }; }
    export const Navigation = Object.freeze({ useNavigation });

    export const environment = Object.freeze({
      ownerOrAuthorName: invocation.ownerOrAuthorName,
      extensionName: invocation.extensionName,
      entryPointName: invocation.entryPointName,
      entryPointType: "command",
      entryPointMode: "no-view",
      commandName: invocation.entryPointName,
      commandMode: "no-view",
      appearance: invocation.appearance,
      theme: invocation.appearance,
      textSize: \#(profile.environmentDisplay(view: false).size),
      launchType: launchContext.type ?? LaunchType.UserInitiated,
      launchContext: launchContext.context == null ? undefined : JSON.parse(launchContext.context),
      isDevelopment: false,
      // This field describes the running host, independently of the SDK version.
      raycastVersion: \#(profile.environmentDisplay(view: false).version),
      supportPath: \#(profile.supportPathExpression(view: false)),
      assetsPath: \#(profile.assetsPathExpression(view: false)),
      canAccess(api) {
        if (api === LocalStorage || Object.values(LocalStorage).includes(api)) {
          return typeof globalThis.keylane.updateLocalStorage === "function";
        }
        if (api === openExtensionPreferences || api === openCommandPreferences) {
          return typeof globalThis.keylane.openPreferences === "function";
        }
        if (api === captureException && \#(profile.usesTinycastHostSemantics)) return true;
        if (api === captureException || api === captureMemorySnapshot) {
          return typeof globalThis.keylane.captureMemoryUsage === "function";
        }
        if (api === Cache) return typeof globalThis.keylane.updateCache === "function";
        const grants = globalThis.keylane.desktopGrants ?? [];
        if (api === Clipboard.copy || api === copyTextToClipboard) return grants.includes("clipboard.write") || typeof globalThis.keylane.copy === "function";
        if (api === Clipboard.paste) return grants.includes("clipboard.paste");
        if (api === Clipboard.clear) return grants.includes("clipboard.clear");
        if (api === Clipboard.read || api === Clipboard.readText) return grants.includes("clipboard.text.read") || grants.includes("clipboard.read") || grants.includes("clipboard.history.read");
        if ([getApplications, getDefaultApplication, getFrontmostApplication].includes(api)) return grants.includes("desktop.applications.read");
        if (api === WindowManagement) return grants.includes("desktop.windows.active.read") && grants.includes("desktop.windows.visible.read");
        if (api === WindowManagement.setWindowBounds) return grants.includes(windowWrite);
        if (api === WindowManagement.getActiveWindow) return grants.includes("desktop.windows.active.read");
        if (api === WindowManagement.getWindowsOnActiveDesktop) return grants.includes("desktop.windows.visible.read");
        if (api === getSelectedFinderItems) return grants.includes("desktop.finder.selection");
        if (api === getSelectedText) return grants.includes("desktop.selection.transform") || grants.includes("desktop.selection.read");
        if (api === open) return grants.includes("files.selection.open") || grants.includes("desktop.web.open");
        if (api === showInFinder || api === __keylanePreviewSelectedFile || api === __keylaneOpenSelectedFileWith)
          return grants.includes("files.selection.open");
        if (api === trash) return grants.includes("files.selection.trash");
        if (api === showHUD || api === showToast || api === Toast) return typeof globalThis.keylane.toast === "function";
        if (api === clearSearchBar) return typeof globalThis.keylane.clearSearch === "function";
        if (api === popToRoot) return typeof globalThis.keylane.popToRoot === "function";
        if (api === closeMainWindow) return typeof globalThis.keylane.closeWindow === "function";
        return false;
      },
    });

    let nextToastID = 1;
    let visibleToast;

    const preferenceValues = globalThis.keylane.preferences;
    for (const value of Object.values(preferenceValues)) {
      if (value !== null && typeof value === "object") Object.freeze(value);
    }
    export function getPreferenceValues() {
      return { ...preferenceValues };
    }

    const preferenceEntries = Object.create(null);
    for (const field of globalThis.keylane.preferenceFields ?? []) {
      const { name, type, required = false, title = name, description = "", ...optional } = field;
      const entry = { name, type, required, title, description };
      for (const key of ["default", "placeholder", "label"]) {
        if (Object.hasOwn(optional, key)) entry[key] = optional[key];
      }
      if (optional.data) entry.data = Object.freeze(optional.data.map(option => Object.freeze({ ...option })));
      if (Object.hasOwn(preferenceValues, name)) entry.value = preferenceValues[name];
      preferenceEntries[name] = Object.freeze(entry);
    }
    export const preferences = Object.freeze(preferenceEntries);

    export async function openExtensionPreferences() {
      if (!globalThis.keylane.openPreferences?.("extension")) throw new Error("Opening extension preferences is unavailable");
    }

    export async function openCommandPreferences() {
      if (!globalThis.keylane.openPreferences?.("command")) throw new Error("Opening command preferences is unavailable");
    }

    export function captureException(exception) {
      \#(profile.exceptionConsole)
      globalThis.keylane.captureExceptionCategory?.(typeof exception);
    }

    export function captureMemorySnapshot(label) {
      if (typeof label === "string") globalThis.keylane.captureMemoryUsage?.();
    }

    function desktopRequest(method, capability, payload) {
      const api = globalThis.keylane;
      if (!api.desktopGrants?.includes(capability)) throw new Error("Desktop permission unavailable: " + capability);
      const value = api.desktop?.(method, payload);
      if (typeof value !== "string") throw new Error("Desktop operation did not complete");
      return JSON.parse(value);
    }
    if (globalThis.keylane.desktopGrants?.includes("oauth.authorize")) {
      installAuthorization(url => desktopRequest("oauthAuthorize", "oauth.authorize", url));
    }
    function desktopOperation(kind, capability, values) {
      return desktopRequest("operation", capability, JSON.stringify({ kind, ...values }));
    }
    function desktopQuery(kind, capability, target) {
      return desktopRequest("query", capability, target === undefined ? kind : kind + ":" + target);
    }
    \#(MacOSReviewedClipboard.javascript(for: profile))
    export const Clipboard = Object.freeze({
      async copy(content, options) {
        if (globalThis.keylane.desktopGrants?.includes("clipboard.write")) {
          desktopRequest("operation", "clipboard.write", clipboardPayload("copy", content, options));
        } else {
          content = clipboardInput(content);
          const text = typeof content === "string" || typeof content === "number" ? String(content)
            : content && typeof content.text === "string" && content.html == null && content.file == null ? content.text : undefined;
          if (text === undefined || options !== undefined || !globalThis.keylane.copy?.(text)) {
            throw new Error("Clipboard copy is unavailable");
          }
        }
      },
      async paste(content, options) { desktopRequest("operation", "clipboard.paste", clipboardPayload("paste", content, options)); },
      async clear() { desktopOperation("clear", "clipboard.clear"); },
      async read(options) {
        const offset = typeof options === "number" ? options : options?.offset ?? 0;
        if (!Number.isInteger(offset) || offset < 0 || offset > 5) throw new RangeError("Invalid clipboard history offset");
        if (offset !== 0 && !currentClipboardOnly()) return desktopRequest("clipboardHistory", "clipboard.history.read", String(offset));
        if (globalThis.keylane.desktopGrants?.includes("clipboard.text.read")) {
          return desktopQuery("clipboardText", "clipboard.text.read");
        }
        return desktopQuery("clipboard", "clipboard.read");
      },
      \#(profile.usesTinycastHostSemantics ? MacOSReviewedClipboard.tinycastReadText : "async readText(options) { return (await Clipboard.read(options)).text; }")
    });
    export const copyTextToClipboard = Clipboard.copy;
    export const pasteText = Clipboard.paste;
    export const clearClipboard = Clipboard.clear;
    export const BrowserExtension = Object.freeze({
      async getTabs() { return desktopRequest("browserTabs", "browser.tabs.approved.read", "{}"); },
      async getContent(options = {}) {
        if (options.cssSelector != null || (options.format != null && options.format !== "text"))
          throw new TypeError("Only approved plain text is supported");
        return desktopRequest("browserText", "browser.document.text.read", JSON.stringify({ tabId: options.tabId, format: "text" }));
      },
    });
    const windowWrite = "desktop.windows.write";
    const reviewedWindow = window => globalThis.keylane.desktopGrants?.includes(windowWrite) ? window :
      { ...window, positionable: false, resizable: false, fullScreenSettable: false };
    export const WindowManagement = Object.freeze({
      async getActiveWindow() { return reviewedWindow(desktopQuery("activeWindow", "desktop.windows.active.read")); },
      async getWindowsOnActiveDesktop() { return desktopQuery("visibleWindows", "desktop.windows.visible.read").map(reviewedWindow); },
      async setWindowBounds(options) { desktopRequest("setWindowBounds", windowWrite, JSON.stringify(options)); },
    });
    export async function getSelectedText() {
      if (globalThis.keylane.desktopGrants?.includes("desktop.selection.transform")) {
        return desktopQuery("transformSelection", "desktop.selection.transform");
      }
      return desktopQuery("selectedText", "desktop.selection.read");
    }
    export async function getSelectedFinderItems() { return desktopQuery("selectedFinderItems", "desktop.finder.selection"); }
    export async function getFrontmostApplication() { return desktopQuery("frontmostApplication", "desktop.applications.read"); }
    export async function getApplications(target) { return desktopQuery("applications", "desktop.applications.read", target); }
    export async function getDefaultApplication(target) { return desktopQuery("defaultApplication", "desktop.applications.read", target); }
    export async function open(target, application) {
      if (application == null && (target === "raycast://confetti" || target === "raycast://extensions/raycast/raycast/confetti")
          && globalThis.keylane.celebrate?.("")) return;
      const app = typeof application === "object" ? application?.bundleId : application;
      const web = typeof target === "string" && /^https?:/i.test(target) && app == null;
      desktopOperation(web ? "browser" : "open", web ? "desktop.web.open" : "files.selection.open", { target, application: app });
    }
    export async function showInFinder(target) {
      desktopOperation("reveal", "files.selection.open", { target });
    }

    async function selectedFilePresentation(kind, target) {
      if (typeof target !== "string" || !/^\/selection\/[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(target))
        throw new TypeError("Choose a selected file");
      desktopOperation(kind, "files.selection.open", { target });
    }
    // Native Keylane bridges. Raycast's JSX Actions still belong to view commands.
    export async function __keylanePreviewSelectedFile(target) {
      await selectedFilePresentation("preview", target);
    }
    export async function __keylaneOpenSelectedFileWith(target) {
      await selectedFilePresentation("openWith", target);
    }

    export async function trash(target) {
      const targets = Array.isArray(target) ? target : [target];
      if (targets.length < 1 || targets.length > 8 || new Set(targets).size !== targets.length ||
          !targets.every(path => typeof path === "string" && /^\/selection\/[0-9a-f-]{36}$/i.test(path))) {
        throw new TypeError("Choose up to eight distinct selected files");
      }
      const outcome = desktopRequest("trash", "files.selection.trash", JSON.stringify(targets));
      if (outcome.status !== "success") throw new Error("Trash moved " + (Number(outcome.moved) || 0) + " of " + targets.length + " items");
    }

    function toastOptions(options) {
      const { title, message, style = ToastStyle.Success, primaryAction, secondaryAction } = options ?? {};
      for (const action of [primaryAction, secondaryAction]) {
        if (action == null) continue;
        if (!\#(profile.usesTinycastHostSemantics ? "true" : "false") ||
            typeof action.title !== "string" || !action.title.trim() || typeof action.onAction !== "function")
          throw new TypeError("Toast actions are unavailable");
      }
      if (typeof title !== "string" || (message !== undefined && typeof message !== "string")
          || !Object.values(ToastStyle).includes(style)) {
        throw new TypeError("Invalid toast options");
      }
      if (new TextEncoder().encode(title).length + new TextEncoder().encode(message ?? "").length > 2048) {
        throw new RangeError("Toast text exceeds the feedback limit");
      }
      return { title, message, style, primaryAction, secondaryAction };
    }

    function emitToast(event) {
      if (!globalThis.keylane.toast?.(JSON.stringify(event))) throw new Error("Toast is unavailable");
    }

    export class Toast {
      #id;
      #options;

      static get Style() { return ToastStyle; }

      constructor(options) {
        this.#options = toastOptions(options);
      }

      get primaryAction() { return this.#options.primaryAction; }
      set primaryAction(value) { this.#set("primaryAction", value); }
      get secondaryAction() { return this.#options.secondaryAction; }
      set secondaryAction(value) { this.#set("secondaryAction", value); }
      get title() { return this.#options.title; }
      set title(value) { this.#set("title", value); }

      get message() { return this.#options.message; }
      set message(value) { this.#set("message", value); }

      get style() { return this.#options.style; }
      set style(value) { this.#set("style", value); }

      #set(key, value) {
        if (this.#options[key] === value) return;
        const options = toastOptions({ ...this.#options, [key]: value });
        if (visibleToast === this && !this.#interactive) {
          const { title, message, style } = options;
          emitToast({ operation: "update", id: this.#id, title, message, style });
        }
        this.#options = options;
      }

      #interactive = false;
      async show() {
        const id = nextToastID++;
        const { title, message, style, primaryAction, secondaryAction } = this.#options;
        this.#interactive = !!((primaryAction || secondaryAction) && globalThis.keylane.desktopGrants?.includes("feedback.toast"));
        if (this.#interactive) {
          // Resolve the last visible toast after the command settles. Closures stay in this guest.
          globalThis.__keylaneFinishToast = async () => {
            if (visibleToast !== this || this.#id !== id) return;
            const { title, message, style, primaryAction, secondaryAction } = this.#options;
            const event = JSON.stringify({ operation: "show", id, title, message, style });
            const slot = globalThis.keylane.desktop("toastAction", JSON.stringify({
              event, primary: primaryAction?.title, secondary: secondaryAction?.title
            }));
            visibleToast = undefined;
            const action = slot === "1" ? primaryAction : slot === "2" ? secondaryAction : null;
            if (action) await action.onAction(this);
          };
        } else emitToast({ operation: "show", id, title, message, style });
        this.#id = id;
        visibleToast = this;
        return this;
      }

      async hide() {
        if (visibleToast !== this) return;
        if (!this.#interactive) emitToast({ operation: "hide", id: this.#id });
        visibleToast = undefined;
      }
    }

    export async function showToast(options, legacyTitle, legacyMessage) {
      const toast = new Toast(typeof options === "string"
        ? { style: options, title: legacyTitle, message: legacyMessage } : options);
      await toast.show();
      return toast;
    }

    function closeOptions(options) {
      if (options !== undefined && (options === null || typeof options !== "object" || Array.isArray(options))) {
        throw new Error("Invalid closeMainWindow options");
      }
      const fields = options ?? {};
      const { clearRootSearch = false, popToRootType = PopToRootType.Default } = fields;
      if (Object.keys(fields).some(key => key !== "clearRootSearch" && key !== "popToRootType")
          || typeof clearRootSearch !== "boolean" || !Object.values(PopToRootType).includes(popToRootType)) {
        throw new Error("Unsupported closeMainWindow options");
      }
      return { clearRootSearch, popToRootType };
    }

    export async function closeMainWindow(options) {
      const { clearRootSearch, popToRootType } = \#(profile.closeWindowOptionsExpression);
      // Keep the version-one boolean representation for default behavior.
      const payload = popToRootType === PopToRootType.Default
        ? String(clearRootSearch) : popToRootType + ":" + clearRootSearch;
      if (!globalThis.keylane.closeWindow?.(payload)) {
        throw new Error("Closing the main window is unavailable");
      }
    }

    function navigationFlag(options, field, fallback) {
      if (options === undefined) return fallback;
      if (options === null || typeof options !== "object" || Array.isArray(options)
          || Object.keys(options).some(key => key !== field)
          || (options[field] !== undefined && typeof options[field] !== "boolean")) {
        throw new TypeError("Invalid navigation options");
      }
      return options[field] ?? fallback;
    }

    export async function clearSearchBar(options) {
      const scroll = navigationFlag(options, "forceScrollToTop", true);
      if (!globalThis.keylane.clearSearch?.(String(scroll))) throw new Error("Clearing search is unavailable");
    }

    export async function popToRoot(options) {
      const clear = navigationFlag(options, "clearSearchBar", true);
      if (!globalThis.keylane.popToRoot?.(String(clear))) throw new Error("Returning to root is unavailable");
    }

    export async function showHUD(title, options) {
      const { clearRootSearch, popToRootType } = closeOptions(options);
      const presentation = toastOptions({ title });
      if (clearRootSearch || popToRootType !== PopToRootType.Default) {
        if (!environment.canAccess(showHUD) || !environment.canAccess(closeMainWindow)) {
          throw new Error("HUD cannot clear the root search");
        }
        await closeMainWindow({ clearRootSearch, popToRootType });
      }
      emitToast({ operation: "hud", id: nextToastID++, ...presentation });
      visibleToast = undefined;
    }
    """#
    }
}
