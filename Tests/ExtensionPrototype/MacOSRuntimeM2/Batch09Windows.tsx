import { Action, ActionPanel, BrowserExtension, Detail, WindowManagement, environment } from "@raycast/api";
import { useEffect, useState } from "react";

export default function WindowRead() {
  const [state, setState] = useState("initial");
  const [windowID, setWindowID] = useState("");
  useEffect(() => {
    WindowManagement.getActiveWindow().then(() => setState("unexpected"), () => setState("ready"));
  }, []);
  return <Detail markdown={state} actions={<ActionPanel>
    <Action title="Read approved browser text" onAction={async () => {
      try {
        setState(await BrowserExtension.getContent({ format: "text" }) === "Synthetic page" ? "browser-ok" : "unexpected");
      } catch { setState("browser-denied"); }
    }} />
    <Action title="Read active" onAction={async () => {
      try {
        const result = await WindowManagement.getActiveWindow();
        setWindowID(result.id);
        setState(result.active && result.bounds.position.x === -40 &&
          result.positionable === environment.canAccess(WindowManagement.setWindowBounds) &&
          !("desktopId" in result) && environment.canAccess(WindowManagement.getActiveWindow) ? "active-ok" : "unexpected");
      } catch { setState("active-denied"); }
    }} />
    <Action title="Write window" onAction={async () => {
      try {
        await WindowManagement.setWindowBounds({ id: windowID, bounds: "fullscreen" });
        setState("write-ok");
      } catch { setState("write-denied"); }
    }} />
    <Action title="Read visible" onAction={async () => {
      try {
        const result = await WindowManagement.getWindowsOnActiveDesktop();
        setState(result.length === 1 && result[0].application.name === "Synthetic Window" ? "visible-ok" : "unexpected");
      } catch { setState("visible-denied"); }
    }} />
  </ActionPanel>} />;
}
