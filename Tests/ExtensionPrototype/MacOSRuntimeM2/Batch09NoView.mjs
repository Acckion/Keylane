import { BrowserExtension, WindowManagement, environment } from "@raycast/api";
export default async function run({ arguments: { mode } }) {
  if (mode.startsWith("browser-")) {
    const allowed = mode === "browser-allowed" || mode === "browser-all-grants";
    const rejects = async task => { try { await task(); return false; } catch { return true; } };
    if (await rejects(() => BrowserExtension.getContent({ format: "html" })) !== true)
      throw new Error("HTML was accidentally exposed");
    if (!allowed && mode !== "browser-revoked") {
      if (!(await rejects(BrowserExtension.getTabs)) || !(await rejects(() => BrowserExtension.getContent())))
        throw new Error("Unapproved browser data");
      return;
    }
    const tabs = await BrowserExtension.getTabs();
    if (tabs.length !== 1 || tabs[0].url !== "https://fixture.example" || !tabs[0].active)
      throw new Error("Wrong approved origin");
    if (allowed) {
      if (await BrowserExtension.getContent({ tabId: tabs[0].id, format: "text" }) !== "Synthetic page")
        throw new Error("Wrong tab content");
    } else if (!(await rejects(() => BrowserExtension.getContent({ tabId: tabs[0].id })))) {
      throw new Error("Revoked document should not be readable");
    }
    return;
  }
  const allowed = mode === "allowed";
  const supportsRead = mode === "no-window" || allowed || mode.startsWith("write-");
  const supportsWrite = mode === "write-allowed" || mode === "write-stale";
  const rejects = async operation => {
    try { await operation(); return false; } catch { return true; }
  };
  if (environment.canAccess(WindowManagement.getActiveWindow) !== supportsRead ||
      environment.canAccess(WindowManagement.getWindowsOnActiveDesktop) !== allowed ||
      environment.canAccess(WindowManagement.setWindowBounds) !== supportsWrite)
    throw new Error("Unexpected window grants");
  if (mode.startsWith("write-")) {
    const active = await WindowManagement.getActiveWindow();
    if (active.positionable !== supportsWrite) throw new Error("Window write ability was not scoped to its grant");
    if (mode === "write-allowed") {
      await WindowManagement.setWindowBounds({ id: active.id, bounds: { position: { x: -60 } } });
      await WindowManagement.setWindowBounds({ id: active.id, bounds: "fullscreen" });
    } else {
      const id = mode === "write-stale" ? "00000000-0000-0000-0000-000000000002" : active.id;
      if (!(await rejects(() => WindowManagement.setWindowBounds({ id, bounds: { position: { x: -60 } } }))))
        throw new Error("Invalid window write was accepted");
    }
    return;
  }
  if (!allowed) {
    if (!(await rejects(WindowManagement.getActiveWindow)) ||
        !(await rejects(WindowManagement.getWindowsOnActiveDesktop)) ||
        !(await rejects(() => WindowManagement.setWindowBounds({id: "00000000-0000-0000-0000-000000000001", bounds: "fullscreen"}))))
      throw new Error("Unexpected window data or write");
    return;
  }
  const active = await WindowManagement.getActiveWindow();
  const visible = await WindowManagement.getWindowsOnActiveDesktop();
  if (active.id !== visible[0]?.id || !active.active || active.application.bundleId !== "fixture.editor" ||
      active.bounds.position.x !== -40 || active.positionable || "desktopId" in active) throw new Error("Invalid projection");
}
