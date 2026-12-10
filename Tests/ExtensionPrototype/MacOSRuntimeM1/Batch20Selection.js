import { Clipboard, getSelectedText, showToast } from "@raycast/api";

export default async function transform() {
  try {
    const selected = await getSelectedText();
    await Clipboard.paste(selected.toUpperCase());
    await showToast({ title: "Replaced selection" });
  } catch {
    await showToast({ title: "No replacement", style: "FAILURE" });
  }
}
