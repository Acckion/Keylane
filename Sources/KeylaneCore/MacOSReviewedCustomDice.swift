import Foundation

enum MacOSReviewedCustomDice {
    static let commandID = "extension:raycast:yonbergman/dice-and-coin/throw-custom-dice"
    static let path = "src/throw-custom-dice.tsx"
    static let entry = MacOSReviewedRaycastCommand.Entry(slug: MacOSReviewedBatch18.dice,
        revision: MacOSReviewedBatch18.revision, apiVersion: "1.104.25", commandID: commandID, argument: nil,
        capabilities: ["preferences.read", "command.metadata", "feedback.toast", "feedback.toast.live", "runtime.short-timers"])

    static func supports(_ command: RaycastExtensionManifest.Command) -> Bool {
        command.id == commandID && command.mode == .noView && command.disabledByDefault
            && command.entry == path && command.backgroundIntervalSeconds == nil && command.arguments.isEmpty
            && command.preferences.count == 2 && Set(command.preferences.map(\.name)) == ["min", "max"]
            && command.preferences.allSatisfy { $0.type == "textfield" && $0.required == true }
    }

    static func permitsOptIn(_ command: RaycastExtensionManifest.Command, source: RaycastStoreSource) -> Bool {
        source.slug == MacOSReviewedBatch18.dice && source.revision == MacOSReviewedBatch18.revision && supports(command)
    }

    static func buildFiles(_ files: [MacOSExtensionBuild.File], entries: [String],
                           source: RaycastStoreSource) throws -> [MacOSExtensionBuild.File] {
        guard source.slug == MacOSReviewedBatch18.dice, source.revision == MacOSReviewedBatch18.revision,
              entries.contains(path) else { return files }
        let snapshot = try MacOSReviewedBatch18.snapshot(for: source)
        guard let original = files.first(where: { $0.path == path }),
              snapshot.files.first(where: { $0.path == path })?.verifies(original.body) == true else {
            throw RaycastStoreArtifactSeal.Failure.integrity
        }
        return files.map { $0.path == path ? .init(path: path, body: Data(projectedSource.utf8)) : $0 }
    }

    // The live feedback channel accepts text, not guest callbacks. Keep the
    // per-command settings discoverable through the host and never open them
    // automatically after an invalid input.
    private static let projectedSource = #"""
    import { getPreferenceValues, showToast, Toast, updateCommandMetadata } from "@raycast/api";

    function integer(input) {
      if (typeof input !== "string" || !/^[+-]?\d+$/.test(input.trim())) return undefined;
      const result = Number(input);
      return Number.isSafeInteger(result) ? result : undefined;
    }

    export default async function roll() {
      const preference = getPreferenceValues();
      const min = integer(preference.min);
      const max = integer(preference.max);
      const count = max - min + 1;
      if (min === undefined || max === undefined || max <= min || !Number.isSafeInteger(count)) {
        await updateCommandMetadata({ subtitle: "Dice & Coin" });
        await showToast({ style: Toast.Style.Failure, title: "Invalid Dice Range",
          message: "Set two integers in the command preferences, with minimum less than maximum." });
        return;
      }
      const toast = await showToast({ style: Toast.Style.Animated, title: "Throwing custom die…" });
      await updateCommandMetadata({ subtitle: "Dice & Coin: " + min + " to " + max });
      const result = min + Math.floor(Math.random() * count);
      await new Promise(resolve => setTimeout(resolve, 600));
      toast.title = "🎲 " + result;
      toast.style = Toast.Style.Success;
    }
    """#
}
