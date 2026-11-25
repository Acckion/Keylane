import { MenuBarExtra, environment, updateCommandMetadata, launchCommand, LaunchType } from "@raycast/api";
import { useFetch } from "@raycast/utils";

export default function Command(props) {
  if (props.launchType !== environment.launchType || environment.launchContext?.label !== "测试"
      || props.launchContext?.label !== "测试" || props.fallbackText !== "fallback")
    throw new Error("Missing invocation");
  const { data, isLoading } = useFetch("https://fixture.example/menu", { onError: () => {} });
  return <MenuBarExtra title={data?.value ?? "Waiting"} tooltip={props.launchType} isLoading={isLoading}>
    <MenuBarExtra.Section title="Tools">
      <MenuBarExtra.Submenu title="Details">
        <MenuBarExtra.Item title="Run" shortcut={{ key: "r", modifiers: ["cmd", "shift"] }}
          onAction={async () => {
            try { await launchCommand({ name: "other", type: LaunchType.UserInitiated, extensionName: "different" }); }
            catch { await updateCommandMetadata({ subtitle: "Clicked" }); return; }
            throw new Error("Cross-extension launch was accepted");
          }} />
        <MenuBarExtra.Separator />
        <MenuBarExtra.Item title="Inactive" />
      </MenuBarExtra.Submenu>
    </MenuBarExtra.Section>
  </MenuBarExtra>;
}
