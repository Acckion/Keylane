import { environment, LaunchType, launchCommand, updateCommandMetadata } from "@raycast/api";

export default async function Command(options) {
  if (options.launchType !== environment.launchType || options.launchContext?.scope !== "fixture" ||
      environment.launchContext?.scope !== "fixture" || options.fallbackText !== "中文") throw Error("Missing launch input");
  await updateCommandMetadata({ subtitle: options.launchType });
  if (options.launchType === LaunchType.UserInitiated) {
    await launchCommand({ name: "target", type: LaunchType.Background, context: { result: "test" }, fallbackText: "fallback" });
  }
}
