/// Mirror DesktopAction.valid and Interaction's wire bound before dispatch.
/// Token ownership, revocation and permission checks remain host responsibilities.
enum MacOSReviewedClipboard {
    // Keep history results untouched and evaluate a guest offset getter only once.
    static let tinycastReadText = #"""
    async readText(options) {
      const offset = typeof options === "number" ? options : options?.offset ?? 0;
      const { text } = await Clipboard.read({ offset });
      return (offset === 0 || currentClipboardOnly()) && text === undefined ? "" : text;
    }
    """#

    static func javascript(for profile: MacOSNodeSemantics, view: Bool = false) -> String {
    #"""
    const trialClipboard = \#(profile.usesTinycastHostSemantics);
    // Tinycast reads the current item regardless of offset. Preserve the
    // separately authorized history path for commands that actually have it.
    function currentClipboardOnly() {
      if (!trialClipboard) return false;
      const has = name => \#(view ? "grants.has(name)" : "globalThis.keylane.desktopGrants?.includes(name)");
      const canRead = has("clipboard.read") || (\#(!view) && has("clipboard.text.read"));
      return canRead && !has("clipboard.history.read");
    }
    function clipboardInput(content) {
      return trialClipboard && content == null ? "" : content;
    }
    function clipboardPayload(kind, content, options, copyAction) {
      function checkSize(value, limit) {
        if (typeof value !== "string") throw new TypeError("Invalid clipboard content");
        // Avoid allocating an encoded copy of an unbounded guest string.
        let bytes = 0;
        for (const character of value) {
          const scalar = character.codePointAt(0);
          if (scalar >= 0xd800 && scalar <= 0xdfff) throw new TypeError("Invalid clipboard Unicode");
          bytes += scalar < 128 ? 1 : scalar < 2048 ? 2 : scalar < 65536 ? 3 : 4;
          if (bytes > limit) throw new RangeError("Clipboard content too large");
        }
      }
      if (!copyAction) content = clipboardInput(content);
      const plain = typeof content === "string" || typeof content === "number";
      function representation(value) {
        if (trialClipboard && (typeof value === "boolean" || Number.isFinite(value))) return String(value);
        return value;
      }
      const file = plain ? undefined : content?.file;
      const target = trialClipboard && file === "" ? undefined : file;
      const preferFile = trialClipboard && target != null;
      const html = plain || preferFile ? undefined : representation(content?.html);
      const text = plain ? String(content) : preferFile ? undefined : representation(content?.text) ?? (trialClipboard ? html : undefined);
      const concealed = trialClipboard && kind === "copy" && options?.transient === true
        ? true : options?.concealed;
      if (concealed != null && typeof concealed !== "boolean") throw new TypeError("Invalid clipboard option");
      if (target != null) {
        if (text != null || html != null || typeof target !== "string" ||
            !/^\/selection\/[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(target) ||
            !target.startsWith("/selection/")) throw new TypeError("Invalid clipboard file");
      } else {
        if (text == null && html == null) throw new TypeError("Missing clipboard content");
        if (text != null) checkSize(text, 4096);
        if (html != null) checkSize(html, 4096);
      }
      const payload = JSON.stringify({ kind, text, html, target, concealed, copyAction });
      checkSize(payload, 16 * 1024);
      return payload;
    }
    """#
    }
}

extension MacOSNodeSemantics {
    var usesTinycastHostSemantics: Bool {
        #if KEYLANE_LOCAL_STORE_TEST
        return self == .tinycast
        #else
        return false
        #endif
    }
}
