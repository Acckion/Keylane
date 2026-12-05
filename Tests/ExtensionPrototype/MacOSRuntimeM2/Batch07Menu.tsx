import { useState } from "react";
import { MenuBarExtra, environment, updateCommandMetadata, launchCommand, LaunchType } from "@raycast/api";
import { useFetch } from "@raycast/utils";

export default function Command(props) {
  if (props.launchType !== environment.launchType || environment.launchContext?.label !== "测试"
      || props.launchContext?.label !== "测试" || props.fallbackText !== "fallback")
    throw new Error("Missing invocation");
  const [clicked, setClicked] = useState("");
  const { data, isLoading } = useFetch("https://fixture.example/menu", { onError: () => {} });
  return <MenuBarExtra title={clicked || data?.value || "Waiting"} tooltip={props.launchType} isLoading={isLoading}>
    <MenuBarExtra.Section title="Tools">
      <MenuBarExtra.Submenu title="Details">
        <MenuBarExtra.Item title="Run" shortcut={{ key: "r", modifiers: ["cmd", "shift"] }}
          alternate={<MenuBarExtra.Item title="Alternate" onAction={event => {
            if (!["left-click", "right-click"].includes(event.type)) throw new Error("Invalid menu event");
            setClicked(event.type === "right-click" ? "Alternate right-clicked" : "Alternate clicked");
          }} />}
          onAction={async event => {
            if (event.type !== "left-click") throw new Error("Invalid menu event");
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
