import { Clipboard, getSelectedFinderItems, getApplications, open, trash } from "@raycast/api";

export default async function run({ arguments: { mode } }) {
  const accepted = async (action) => { try { await action(); return true; } catch { return false; } };
  if (mode === "background" || mode === "denied") {
    if (await accepted(() => open("https://example.invalid/fixture"))) throw new Error("Desktop access was not denied");
    return;
  }
  const [file] = await getSelectedFinderItems();
  const apps = await getApplications(file.path);
  if (apps[0]?.bundleId !== "fixture.editor" || (await Clipboard.readText()) !== "synthetic") throw new Error("Invalid reply");
  await open(file.path, apps[0]);
  if (await Clipboard.readText({ offset: 1 }) !== "prior fixture") throw new Error("Wrong historical clip");
  await trash(file.path);
  const pasted = await accepted(() => Clipboard.paste("fixture"));
  if (pasted !== (mode === "allowed")) throw new Error("Incorrect completion result");
}
