import Foundation

enum MacOSReviewedJSONFormat {
    static let slug = "json-format"
    static let revision = "e38232e713cc42a58cac81b8d3af9261fd1624e5"
    static let sdk = "1.81.2"
    static let entry = MacOSReviewedRaycastCommand.Entry(mode: .view, slug: slug, revision: revision, apiVersion: sdk,
        commandID: "extension:raycast:destiner/json-format/formatToJsonValue", argument: nil,
        capabilities: ["view.render", "storage.request", "clipboard.write"])

    static let clipboard = MacOSReviewedRaycastCommand.Entry(slug: slug, revision: revision, apiVersion: sdk,
        commandID: "extension:raycast:destiner/json-format/formatClipboard", argument: nil,
        capabilities: ["clipboard.text.read", "clipboard.write", "clipboard.paste", "preferences.read", "navigation.close", "feedback.toast"])
    static let selection = MacOSReviewedRaycastCommand.Entry(slug: slug, revision: revision, apiVersion: sdk,
        commandID: "extension:raycast:destiner/json-format/formatSelection", argument: nil,
        capabilities: ["desktop.selection.transform", "clipboard.write", "clipboard.paste", "preferences.read", "navigation.close", "feedback.toast"])
    static let lines = MacOSReviewedRaycastCommand.Entry(mode: .view, slug: slug, revision: revision, apiVersion: sdk,
        commandID: "extension:raycast:destiner/json-format/formatJsonLines", argument: nil,
        capabilities: ["view.render", "clipboard.write", "clipboard.paste", "preferences.read"])
    static let form = MacOSReviewedRaycastCommand.Entry(mode: .view, slug: slug, revision: revision, apiVersion: sdk,
        commandID: "extension:raycast:destiner/json-format/index", argument: nil,
        capabilities: ["view.render", "clipboard.write", "clipboard.paste", "preferences.read"])
    static let selectionPreview = MacOSReviewedRaycastCommand.Entry(mode: .view, slug: slug, revision: revision, apiVersion: sdk,
        commandID: "extension:raycast:destiner/json-format/formatSelectionAndShow", argument: nil,
        capabilities: ["view.render", "desktop.selection.read", "clipboard.write", "preferences.read"])
    private static let selectionPreviewPath = "src/formatSelectionAndShow.tsx"
    private static let formPath = "src/index.tsx"
    private static let linesPath = "src/formatJsonLines.tsx"
    private static let clipboardPath = "src/formatClipboard.tsx"
    private static let selectionPath = "src/formatSelection.tsx"
    static let beautifierPath = "js/lib/beautify.js"
    private static let beautifierDigest = "sha512-9/KXeZUKKJwqCXUdBxFJ3vPh467OCckSBmYDwSK/EtV090K+iMJ7zx2S3HLVDIWFQdqMIsZWbnaGiba18aWhaA=="

    static func snapshot(for source: RaycastStoreSource) throws -> RaycastStoreSnapshot {
        guard source.slug == slug, source.revision == revision else { throw RaycastStoreArtifactSeal.Failure.identity }
        let treeSHA = "362e0308e4e4207397f7e2e514aeeedb0c484cf5"
        let tree = """
        {"sha":"\(treeSHA)","truncated":false,"tree":[
        {"path":".eslintrc.json","mode":"100644","type":"blob","sha":"e6258e11d914332362f1d501cb01a7163c1cf29a","size":46},
        {"path":".gitignore","mode":"100644","type":"blob","sha":"065518417eff916e6b1b65dd8ebdf067bfe1ef6e","size":251},
        {"path":".prettierrc","mode":"100644","type":"blob","sha":"fc0f5030683fa6196d08943646300755fce2f207","size":48},
        {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"e2c4163292a72a0d17b84d54a13191e33b7bd08d","size":2316},
        {"path":"README.md","mode":"100644","type":"blob","sha":"4cc9b0fe70f0a0baac65a5de6efe30dad6c76208","size":1072},
        {"path":"assets","mode":"040000","type":"tree","sha":"23e1f1259e9d1f7055d9423f5cec777bfdcbfe11"},
        {"path":"assets/command-icon.png","mode":"100644","type":"blob","sha":"d4c0b00716240fd077f71e6a2787ca7b26d8ebf4","size":237176},
        {"path":"metadata","mode":"040000","type":"tree","sha":"c49eeddfefe1fe06b5f864e51788844fc7b90866"},
        {"path":"metadata/json-format-1.png","mode":"100644","type":"blob","sha":"ae9070460e1c7283b4cbcf9f363be801cad8050d","size":2055181},
        {"path":"metadata/json-format-2.png","mode":"100644","type":"blob","sha":"9323fb838ac32cedbfff17593020830e59e3581a","size":2130318},
        {"path":"metadata/json-format-3.png","mode":"100644","type":"blob","sha":"88f605380b39c702a546a61e88338bea2a7ff2f5","size":1988565},
        {"path":"package-lock.json","mode":"100644","type":"blob","sha":"1d570bdfd0fa422a51562484f863345ffff5edab","size":97879},
        {"path":"package.json","mode":"100644","type":"blob","sha":"12c13bf16ff0f5d1b77472583091c1515be387c7","size":3483},
        {"path":"src","mode":"040000","type":"tree","sha":"8ef7d960c9fa1117e86b2689374858f5a6bb2001"},
        {"path":"src/formatClipboard.tsx","mode":"100644","type":"blob","sha":"817cb39adfa538f41caa184f85ccf87b6b02caa3","size":253},
        {"path":"src/formatJsonLines.tsx","mode":"100644","type":"blob","sha":"b41256d035ed3d3f3f256de03cc4a1de9f3b3937","size":1483},
        {"path":"src/formatSelection.tsx","mode":"100644","type":"blob","sha":"618520a1475e15874e92321f13855fa39095b883","size":248},
        {"path":"src/formatSelectionAndShow.tsx","mode":"100644","type":"blob","sha":"2c6a674020887f0574a575c367545070bbf4e98e","size":423},
        {"path":"src/formatToJsonValue.tsx","mode":"100644","type":"blob","sha":"b66daf7253d5ec33bccf7e92f36ba8fa9ac8943f","size":920},
        {"path":"src/formattedJsonDetail.tsx","mode":"100644","type":"blob","sha":"2f88fdd1da3962fb7a338de1190b6ad6f962f557","size":913},
        {"path":"src/index.tsx","mode":"100644","type":"blob","sha":"61bff5a16e0877e880a1d773106ce2ad8ba5722b","size":1408},
        {"path":"src/jsonTreeView.tsx","mode":"100644","type":"blob","sha":"05708fec146f5e02c71016d158b1ff85818b3749","size":2304},
        {"path":"src/utils.ts","mode":"100644","type":"blob","sha":"cb60e3b82252a9a1c0eb76f8a071a95da864a013","size":3782},
        {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"abb15806beca5a20e5408097fbaf39c6c7517129","size":409}
        ]}
        """
        return try .init(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(tree.utf8))
    }

    static func matches(_ package: RaycastStoreSourcePackage) -> Bool {
        guard let pin = try? snapshot(for: package.source), package.files.count == pin.files.count else { return false }
        return pin.files.allSatisfy { file in package.files[file.path].map(file.verifies) == true }
    }

    static func usesBrowserBeautifier(_ node: RaycastStoreDependencyPlan.Node, source: RaycastStoreSource?,
                                    target: RaycastStoreBuildDependencies.Target) -> Bool {
        target == .macOSArm64 && source?.slug == slug && source?.revision == revision &&
            node.path == "node_modules/js-beautify" && node.name == "js-beautify" &&
            node.version == "1.15.4" && node.integrity == beautifierDigest
    }

    static func buildFiles(_ files: [MacOSExtensionBuild.File], entries: [String],
                           source: RaycastStoreSource) throws -> [MacOSExtensionBuild.File] {
        guard source.slug == slug, source.revision == revision else { return files }
        let selected = Set(entries).intersection([clipboardPath, selectionPath, linesPath, formPath, selectionPreviewPath])
        guard !selected.isEmpty else { return files }
        let pin = try snapshot(for: source)
        guard selected.allSatisfy({ path in
            guard let file = files.first(where: { $0.path == path }) else { return false }
            return pin.files.first(where: { $0.path == path })?.verifies(file.body) == true
        }) else { throw RaycastStoreArtifactSeal.Failure.integrity }
        // Do not import upstream utils.ts: its JavaScript object fallback evaluates input.
        return files.map {
            guard selected.contains($0.path) else { return $0 }
            let replacement: String
            switch $0.path {
            case linesPath: replacement = formSource(lines: true)
            case formPath: replacement = formSource(lines: false)
            case selectionPreviewPath: replacement = [strictFormattingSource, sharedOutputSource, selectionPreviewSource].joined(separator: "\n")
            default: replacement = commandSource(fromSelection: $0.path == selectionPath)
            }
            return .init(path: $0.path, body: Data(replacement.utf8))
        }
    }

    static func permitsPreference(_ entry: RaycastStorePreferenceSchema.Entry, commandID: String) -> Bool {
        guard entry.id.scope == .command(commandID), entry.field.required != true else { return false }
        switch (commandID, entry.id.name, entry.field.type) {
        case (lines.commandID, "autopaste", "checkbox"), (form.commandID, "autopaste", "checkbox"),
             (form.commandID, "indent", "dropdown"), (selectionPreview.commandID, "indent", "dropdown"): return true
        default: return false
        }
    }

    private static func formSource(lines: Bool) -> String {
        let config = lines
            ? #"const previewTitle = "Formatted JSON Lines", documentName = "JSON Lines", inputHint = "Paste JSON Array here…", invalidTitle = "Enter a Valid Nonempty JSON Array"; const convert = compactLines;"#
            : #"const previewTitle = "Formatted JSON", documentName = "JSON", inputHint = "Paste JSON here…", invalidTitle = "Enter Valid JSON"; const convert = formatStrictJSON;"#
        return [lines ? compactLinesSource : strictFormattingSource, config, sharedOutputSource, sharedFormSource].joined(separator: "\n")
    }

    private static let compactLinesSource = #"""
    // Strict JSON.parse checks the whole array before returning any row. Keep
    // each validated token verbatim instead of round-tripping through JS Number.
    function compactLines(input) {
      const source = input.trim();
      const values = JSON.parse(source);
      if (!Array.isArray(values) || values.length === 0) throw new Error("Expected a nonempty JSON array");
      let depth = 0, quoted = false, escaped = false, output = "";
      for (const character of source.slice(1, -1)) {
        if (quoted) {
          output += character;
          if (escaped) escaped = false;
          else if (character === "\\") escaped = true;
          else if (character === '"') quoted = false;
          continue;
        }
        if (character === '"') quoted = true;
        else if (character === "{" || character === "[") ++depth;
        else if (character === "}" || character === "]") --depth;
        else if (character === "," && depth === 0) { output += "\n"; continue; }
        else if (" \t\n\r".includes(character)) continue;
        output += character;
      }
      return output;
    }
    """#

    private static let sharedOutputSource = #"""
    import { Action, ActionPanel, Clipboard, Detail, Toast, showToast, getPreferenceValues,
             useNavigation } from "@raycast/api";

    async function writeOutput(output, paste, documentName) {
      try {
        if (paste) await Clipboard.paste(output);
        else await Clipboard.copy(output);
      } catch {
        await showToast({ style: Toast.Style.Failure, title: (paste ? "Could Not Paste " : "Could Not Copy ") + documentName });
        return;
      }
      await showToast({ style: Toast.Style.Success, title: (paste ? "Pasted " : "Copied ") + documentName });
    }

    function Preview({ output, paste, title, documentName }) {
      return <Detail navigationTitle={title} markdown={"```json\n" + output + "\n```"}
        actions={<ActionPanel>
          <Action title={paste ? "Paste" : "Copy to Clipboard"} onAction={() => writeOutput(output, paste, documentName)} />
        </ActionPanel>} />;
    }
    """#

    private static let sharedFormSource = #"""
    import { Form } from "@raycast/api";

    export default function Command() {
      const { push } = useNavigation();
      const { indent = "tab", autopaste = false } = getPreferenceValues();
      const paste = autopaste === true;
      async function submit(input, preview) {
        let output;
        try { output = convert(input, indent); }
        catch {
          await showToast({ style: Toast.Style.Failure, title: invalidTitle });
          return;
        }
        if (new TextEncoder().encode(output).length > 4096) {
          await showToast({ style: Toast.Style.Failure, title: "Formatted Result Is Too Large" });
          return;
        }
        if (preview) push(<Preview output={output} paste={paste} title={previewTitle} documentName={documentName} />);
        else await writeOutput(output, paste, documentName);
      }
      return <Form actions={<ActionPanel>
        <Action.SubmitForm title="Format" onSubmit={({ input }) => submit(input, false)} />
        <Action.SubmitForm title="View Result" shortcut={{ modifiers: ["cmd", "shift"], key: "return" }}
          onSubmit={({ input }) => submit(input, true)} />
      </ActionPanel>}>
        <Form.TextArea id="input" title="Input" placeholder={inputHint} />
        <Form.Description text="Press Command + Shift + Enter to view result." />
      </Form>;
    }
    """#

    private static let selectionPreviewSource = #"""
    import { getSelectedText } from "@raycast/api";

    export default function Command() {
      const { push } = useNavigation();
      const { indent = "tab" } = getPreferenceValues();
      async function readSelection() {
        let input;
        try { input = await getSelectedText(); }
        catch {
          await showToast({ style: Toast.Style.Failure, title: "Could Not Read Selection" });
          return;
        }
        let output;
        try { output = formatStrictJSON(input, indent); }
        catch {
          await showToast({ style: Toast.Style.Failure, title: "Selection Does Not Contain Valid JSON" });
          return;
        }
        if (new TextEncoder().encode(output).length > 4096) {
          await showToast({ style: Toast.Style.Failure, title: "Formatted Result Is Too Large" });
          return;
        }
        push(<Preview output={output} paste={false} title="Formatted JSON Selection" documentName="JSON" />);
      }
      return <Detail navigationTitle="Format Selection and Show Result"
        markdown="Choose Read Selection to preview JSON selected in the previous application."
        actions={<ActionPanel><Action title="Read Selection" onAction={readSelection} /></ActionPanel>} />;
    }
    """#

    private static func commandSource(fromSelection: Bool) -> String {
        [strictFormattingSource, noViewSource, (fromSelection
            ? #"export default () => formatReviewedJSON(getSelectedText, "Selection Does Not Contain Valid JSON");"#
            : #"export default () => formatReviewedJSON(Clipboard.readText, "Clipboard Does Not Contain Valid JSON");"#)].joined(separator: "\n")
    }

    private static let strictFormattingSource = #"""
    import { js_beautify } from "js-beautify/js/lib/beautify.js";

    function formatStrictJSON(input, indent) {
      if (typeof input !== "string" || !input.trim()) throw new Error("No JSON input");
      let source = input.trim();
      const value = JSON.parse(source);
      if (typeof value === "string" && value.trim()) {
        // Decode a quoted JSON document without changing ordinary JSON strings.
        const inner = value.trim();
        if (inner.startsWith("{") || inner.startsWith("[")) {
          try { JSON.parse(inner); source = inner; } catch {}
        }
      }
      if (!["tab", "2", "4", "8"].includes(indent)) throw new Error("Invalid indentation");
      const formatted = js_beautify(source, { indent_size: indent === "tab" ? 1 : Number(indent),
        indent_with_tabs: indent === "tab", space_in_empty_paren: true });
      JSON.parse(formatted);
      return formatted;
    }
    """#

    private static let noViewSource = #"""
    import { Clipboard, getSelectedText, getPreferenceValues, closeMainWindow, showToast, Toast } from "@raycast/api";

    async function formatReviewedJSON(readText, invalidTextTitle) {
      let formatted;
      const { indent = "tab", autopaste = false } = getPreferenceValues();
      try {
        formatted = formatStrictJSON(await readText(), indent);
      } catch {
        await showToast({ style: Toast.Style.Failure, title: invalidTextTitle });
        return;
      }
      try {
        if (autopaste === true) await Clipboard.paste(formatted);
        else await Clipboard.copy(formatted);
      } catch {
        await showToast({ style: Toast.Style.Failure, title: autopaste === true ? "Could Not Paste JSON" : "Could Not Copy JSON" });
        return;
      }
      await closeMainWindow();
      await showToast({ style: Toast.Style.Success, title: autopaste === true ? "Pasted JSON" : "Copied JSON" });
    }
    """#
}
