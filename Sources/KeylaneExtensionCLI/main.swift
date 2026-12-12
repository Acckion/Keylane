import Darwin
import Foundation
import KeylaneCore

var usage = """
Usage:
  keylane-extension validate <local-source-directory>
  keylane-extension commands <local-source-directory>

  keylane-extension import-folder <built-directory> <existing-inbox>
  keylane-extension import-raycast <config-directory> <existing-inbox>

Inspect source metadata or stage offline packages without executing extension code.
Imports never overwrite an existing package or enable it in Keylane.
"""

#if KEYLANE_LOCAL_STORE_TEST
usage += "\n  keylane-extension plan-prebuilt <imported-package> <renderer-archives>"
#endif

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments == ["--help"] || arguments == ["-h"] {
    print(usage)
    exit(0)
}

#if KEYLANE_LOCAL_STORE_TEST
if arguments.count == 3, arguments[0] == "plan-prebuilt" {
    do {
        let plan = try RaycastPrebuiltImport.buildPlan(URL(fileURLWithPath: arguments[1], isDirectory: true),
                                                      rendererArchives: URL(fileURLWithPath: arguments[2], isDirectory: true))
        FileHandle.standardOutput.write(try MacOSExtensionBuild.encode(plan))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data(("keylane-extension: rejected prebuilt plan (\(error))\n").utf8))
        exit(1)
    }
}
#endif

if arguments.count == 3, ["import-folder", "import-raycast"].contains(arguments[0]) {
    do {
        let source = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let inbox = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let items = try arguments[0] == "import-folder"
            ? [RaycastPrebuiltImport.folder(source, into: inbox)]
            : RaycastPrebuiltImport.raycast(config: source, into: inbox)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        FileHandle.standardOutput.write(try encoder.encode(items) + Data([10]))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data(("keylane-extension: " + error.localizedDescription + "\n").utf8))
        exit(1)
    }
}

guard arguments.count == 2, ["validate", "commands"].contains(arguments[0]) else {
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(2)
}

do {
    let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
    let manifest = try RaycastExtensionManifest.read(directory: directory)
    if arguments[0] == "validate" {
        print("Valid source metadata: \(manifest.author)/\(manifest.name) (\(manifest.commands.count) commands)")
    } else {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        FileHandle.standardOutput.write(try encoder.encode(manifest) + Data([10]))
    }
} catch {
    let message: String
    if let decoding = error as? DecodingError {
        message = "Invalid package.json: \(decoding)"
    } else {
        message = error.localizedDescription
    }
    FileHandle.standardError.write(Data(("keylane-extension: " + message + "\n").utf8))
    exit(1)
}
