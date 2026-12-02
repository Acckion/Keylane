import { Clipboard, getSelectedFinderItems, getApplications, open, trash, __keylanePreviewSelectedFile, __keylaneOpenSelectedFileWith } from "@raycast/api";

export default async function run({ arguments: { mode } }) {
  const accepted = async (action) => { try { await action(); return true; } catch { return false; } };
  if (mode === "background" || mode === "denied") {
    if (await accepted(() => open("https://example.invalid/fixture")) ||
        await accepted(() => __keylanePreviewSelectedFile("/selection/00000000-0000-0000-0000-000000000001")) ||
        await accepted(() => __keylaneOpenSelectedFileWith("/selection/00000000-0000-0000-0000-000000000001")))
      throw new Error("Desktop access was not denied");
    return;
  }
  const [file] = await getSelectedFinderItems();
  if (mode.startsWith("file-ui-")) {
    if (await accepted(() => __keylaneOpenSelectedFileWith("/etc/hosts"))) throw new Error("Raw paths must be rejected");
    const previewed = await accepted(() => __keylanePreviewSelectedFile(file.path));
    if (mode === "file-ui-revoked") throw new Error("Revoked desktop run returned");
    const opened = await accepted(() => __keylaneOpenSelectedFileWith(file.path));
    if (previewed !== (mode === "file-ui-accepted") || opened !== previewed) throw new Error("Invalid native completion");
    return;
  }
  const apps = await getApplications(file.path);
  if (apps[0]?.bundleId !== "fixture.editor" || (await Clipboard.readText()) !== "synthetic") throw new Error("Invalid reply");
  await open(file.path, apps[0]);
  if (await Clipboard.readText({ offset: 1 }) !== "prior fixture") throw new Error("Wrong historical clip");
  await trash(file.path);
  const pasted = await accepted(() => Clipboard.paste("fixture"));
  if (pasted !== (mode === "allowed")) throw new Error("Incorrect completion result");
}
