import { Action, ActionPanel, Detail, WindowManagement, environment } from "@raycast/api";
import { useEffect, useState } from "react";

export default function WindowRead() {
  const [state, setState] = useState("initial");
  useEffect(() => {
    WindowManagement.getActiveWindow().then(() => setState("unexpected"), () => setState("ready"));
  }, []);
  return <Detail markdown={state} actions={<ActionPanel>
    <Action title="Read active" onAction={async () => {
      try {
        const result = await WindowManagement.getActiveWindow();
        setState(result.active && result.bounds.position.x === -40 && !result.positionable &&
          !("desktopId" in result) && environment.canAccess(WindowManagement.getActiveWindow) ? "active-ok" : "unexpected");
      } catch { setState("active-denied"); }
    }} />
    <Action title="Read visible" onAction={async () => {
      try {
        const result = await WindowManagement.getWindowsOnActiveDesktop();
        setState(result.length === 1 && result[0].application.name === "Synthetic Window" ? "visible-ok" : "unexpected");
      } catch { setState("visible-denied"); }
    }} />
  </ActionPanel>} />;
}
