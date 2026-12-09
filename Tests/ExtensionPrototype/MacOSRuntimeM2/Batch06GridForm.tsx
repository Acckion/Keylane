import { useRef, useState } from "react";
import { Grid, Form, Action, ActionPanel, Detail, FormCheckbox, FormDatePicker, FormDropdown,
  FormDropdownItem, FormDropdownSection, FormSeparator, FormTagPicker, FormTagPickerItem, FormTextArea,
  FormTextField, SubmitFormAction, useNavigation } from "@raycast/api";
import { useForm, FormValidation } from "@raycast/utils";

function Editor() {
  const { push } = useNavigation();
  const [focusLog, setFocusLog] = useState("");
  const nameRef = useRef<{ focus(): void }>(null);
  const { handleSubmit, itemProps, values, focus } = useForm({
    initialValues: { name: "", note: "", accepted: false, kind: "a", tags: [], day: null, secret: "" },
    validation: { name: FormValidation.Required, secret: value => value.length < 3 ? "Too short" : undefined },
    onSubmit(values) {
      if (!FormDatePicker.isFullDay(values.day) || values.secret !== "abc" || values.file.length !== 0)
        throw new Error("Unexpected secure, date or file values");
      push(<Detail markdown={[values.name, values.note, values.accepted, values.kind, ...values.tags,
        values.day.toISOString(), "accepted"].join("|")} />);
    },
  });
  return <Form navigationTitle={"Editor:" + values.name} actions={<ActionPanel><SubmitFormAction title="Save" onSubmit={handleSubmit} />
    <Action title="Focus Name" onAction={() => nameRef.current?.focus()} />
    <Action title="Focus Note" onAction={() => focus("note")} />
    </ActionPanel>}>
    <Form.Description text={focusLog || "**Reviewed form**"} />
    <FormTextField title="Name" {...itemProps.name} ref={node => {
      itemProps.name.ref(node);
      nameRef.current = node;
    }} autoFocus onFocus={event => setFocusLog(old => old + "focus:" + event.target.value + ";")}
      onBlur={event => {
        itemProps.name.onBlur(event);
        setFocusLog(old => old + "blur:" + event.target.value + ";");
      }}
      accessory={<Form.LinkAccessory text="Help" target="https://example.com/help" />} />
    <FormTextArea title="Note" {...itemProps.note} />
    <FormCheckbox label="Accept" {...itemProps.accepted} />
    <FormDropdown title="Type" {...itemProps.kind}><FormDropdownSection title="Types">
      <FormDropdownItem title="A" value="a" /><FormDropdownItem title="B" value="b" />
    </FormDropdownSection></FormDropdown>
    <FormTagPicker title="Tags" {...itemProps.tags}><FormTagPickerItem title="One" value="one" /></FormTagPicker>
    <FormDatePicker title="Date" {...itemProps.day} type={FormDatePicker.Type.Date} min={new Date("2026-01-01")} />
    <Form.PasswordField title="Secret" {...itemProps.secret} />
    <Form.FilePicker id="file" title="Deferred files" />
    <FormSeparator />
  </Form>;
}

export default function Command() {
  const [query, setQuery] = useState("");
  const [picked, setPicked] = useState("");
  if (ActionPanel.Item.PickDate !== Action.PickDate || Action.SubmitForm !== SubmitFormAction ||
      Form.Dropdown.Item !== FormDropdownItem || Form.TagPicker.Item !== FormTagPickerItem) throw Error("Alias mismatch");
  return <Grid columns={4} inset={Grid.Inset.Small} fit={Grid.Fit.Fill} navigationTitle={picked || "Gallery"}
    aspectRatio={1.5} searchText={query} onSearchTextChange={setQuery} filtering
    searchBarAccessory={<Grid.Dropdown tooltip="Categories"><Grid.Dropdown.Section title="Sections">
      <Grid.Dropdown.Item title="All" value="all" />
    </Grid.Dropdown.Section></Grid.Dropdown>}>
    <Grid.EmptyView title="Nothing" />
    <Grid.Section title="Samples" columns={3} inset={Grid.Inset.Zero}>
      <Grid.Item id="emoji" content="🚀" keywords={["火箭"]} actions={<ActionPanel>
        <Action.Push title="Edit" target={<Editor />} />
        <Action.PickDate title="Pick" type={Action.PickDate.Type.DateTime} onChange={value => {
          if (Action.PickDate.isFullDay(value)) throw Error("Unexpected full day");
          setPicked(value.toISOString());
        }} />
      </ActionPanel>} />
      <Grid.Item id="color" title="Blue" content={{ color: "#123456" }} />
    </Grid.Section>
  </Grid>;
}
