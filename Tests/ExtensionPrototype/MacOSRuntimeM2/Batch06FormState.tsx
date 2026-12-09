import { useRef } from "react";
import { Action, ActionPanel, Detail, Form, useNavigation } from "@raycast/api";

type Handle = { reset(): void };
export default function Command() {
  const name = useRef<Handle>(null);
  const password = useRef<Handle>(null);
  const file = useRef<Handle>(null);
  const { push } = useNavigation();
  return <Form actions={<ActionPanel>
    <Action.SubmitForm title="Save" onSubmit={async values => {
      await Promise.resolve();
      if (values.name === "rejected") return false;
      push(<Detail markdown={values.name === "remember-me" && values.password === "synthetic" &&
        values.files.length === 1 ? "submitted" : "wrong-values"} />);
    }} />
    <Action title="Reset" onAction={() => {
      name.current?.reset();
      password.current?.reset();
      file.current?.reset();
    }} />
  </ActionPanel>}>
    <Form.TextField id="name" defaultValue="initial" ref={name} storeValue />
    <Form.TextArea id="note" enableMarkdown />
    <Form.PasswordField id="password" ref={password} storeValue />
    <Form.FilePicker id="files" ref={file} storeValue />
  </Form>;
}
