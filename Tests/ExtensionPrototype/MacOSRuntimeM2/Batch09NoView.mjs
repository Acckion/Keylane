import { WindowManagement, environment } from "@raycast/api";
export default async function run({ arguments: { mode } }) {
  const allowed = mode === "allowed";
  const supportsRead = mode === "no-window" || allowed;
  const rejects = async operation => {
    try { await operation(); return false; } catch { return true; }
  };
  if (environment.canAccess(WindowManagement.getActiveWindow) !== supportsRead ||
      environment.canAccess(WindowManagement.getWindowsOnActiveDesktop) !== allowed ||
      typeof WindowManagement.setWindowBounds !== "undefined") throw new Error("Unexpected window grants");
  if (!allowed) {
    if (!(await rejects(WindowManagement.getActiveWindow)) ||
        !(await rejects(WindowManagement.getWindowsOnActiveDesktop))) throw new Error("Unexpected window data");
    return;
  }
  const active = await WindowManagement.getActiveWindow();
  const visible = await WindowManagement.getWindowsOnActiveDesktop();
  if (active.id !== visible[0]?.id || !active.active || active.application.bundleId !== "fixture.editor" ||
      active.bounds.position.x !== -40 || active.positionable || "desktopId" in active) throw new Error("Invalid projection");
}
