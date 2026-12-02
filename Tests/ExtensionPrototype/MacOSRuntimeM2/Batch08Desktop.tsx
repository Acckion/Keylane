import { Action, ActionPanel, Clipboard, Detail, Form, getSelectedFinderItems, getApplications, getDefaultApplication, getFrontmostApplication, getSelectedText, open, showInFinder, trash } from "@raycast/api";
import { useState } from "react";
import { readFile } from "node:fs/promises";

export default function Batch08Desktop() {
  const [state, setState] = useState("");
  if (state) return <Detail markdown={state}/>;
  return <Form actions={<ActionPanel>
    <Action.SubmitForm title="Submit" onSubmit={async values => {
      if (values.file.length) await showInFinder(values.file[0]);
      setState(values.file.length + "-" + values.file.every(value => value.startsWith("/selection/")));
    }} />
    <Action title="Read" onAction={async () => {
      try { setState(await Clipboard.readText({ offset: 0 }) ?? "empty"); }
      catch { setState("denied"); }
    }} />
    <Action title="Read file" onAction={async () => {
      try {
        const token = "/selection/00000000-0000-0000-0000-000000000001";
        // A fresh gesture is required for each request.
        const [text, bytes] = await Promise.all([readFile(token, "utf8"), readFile(token)]);
        setState(text + "-" + bytes[0]);
      } catch { setState("denied"); }
    }} />
    <Action title="History" onAction={async () => {
      try { setState((await Clipboard.readText({ offset: 2 })) ?? "empty"); }
      catch { setState("blocked"); }
    }} />
    <Action title="History file" onAction={async () => {
      try {
        const item = await Clipboard.read({ offset: 2 });
        setState(item.file?.startsWith("/selection/") ? "history-reference" : "no-reference");
      } catch { setState("blocked"); }
    }} />
    <Action.Trash title="Trash two" paths={["/selection/00000000-0000-0000-0000-000000000001", "/selection/00000000-0000-0000-0000-000000000002"]}
      onTrash={paths => setState("confirmed-" + paths.length)} />
    <Action title="Cancel trash" onAction={async () => {
      try { await trash(["/selection/00000000-0000-0000-0000-000000000001"]); setState("unexpected"); }
      catch { setState("blocked"); }
    }} />
    <Action title="Partial trash" onAction={async () => {
      try {
        await trash(["/selection/00000000-0000-0000-0000-000000000001", "/selection/00000000-0000-0000-0000-000000000002"]);
        setState("unexpected");
      } catch (error) { setState(error.message); }
    }} />
    <Action.Open title="Open file" target="/selection/00000000-0000-0000-0000-000000000001" onOpen={path => setState(path.endsWith("0001") ? "opened" : "wrong file")} />
    <Action.OpenWith title="Open with" path="/selection/00000000-0000-0000-0000-000000000001" onOpen={path => setState(path.endsWith("0001") ? "opened-with" : "wrong file")} />
    <Action.Paste title="Verified paste" content="paste fixture" onPaste={value => setState("pasted-" + value)} />
    <Action title="Failed paste" onAction={async () => {
      try { await Clipboard.paste("declined"); setState("unexpected"); }
      catch { setState("not-pasted"); }
    }} />
    <Action title="Forged" onAction={async () => {
      try { await showInFinder("/etc/hosts"); setState("unexpected"); } catch { setState("blocked"); }
    }} />
    <Action title="Foreign" onAction={async () => {
      try { await showInFinder("/selection/00000000-0000-0000-0000-000000000002"); setState("unexpected"); } catch { setState("blocked"); }
    }} />
  </ActionPanel>}>
    <Form.FilePicker id="file" title="Selected" canChooseFiles={false} canChooseDirectories allowMultipleSelection={false}/>
  </Form>;
}
