enum MacOSReviewedRaycastFormAdapter {
    static let source = #"""
    const DateType = Object.freeze({ Date: "date", DateTime: "date_time" });
    const fullDays = new WeakSet();
    const isFullDay = date => date instanceof Date && fullDays.has(date);
    const ActionDate = ({ onChange, ...props }) => h("pick-date", { ...props, onChange });
    ActionDate.Type = DateType;
    ActionDate.isFullDay = isFullDay;

    const Form = ({ children, actions, ...props }) => h("form", props, children, actions);
    const formField = kind => ({ children, ...props }) => h("field", { ...props, kind }, children);
    Form.TextField = formField("text");
    Form.TextArea = formField("area");
    Form.PasswordField = formField("password");
    Form.Checkbox = formField("checkbox");
    Form.Dropdown = formField("dropdown");
    Form.Dropdown.Item = component("field-option");
    Form.Dropdown.Section = component("field-group");
    Form.TagPicker = formField("tags");
    Form.TagPicker.Item = Form.Dropdown.Item;
    Form.DatePicker = Object.assign(formField("date"), { Type: DateType, isFullDay });
    Form.FilePicker = formField("file");
    Form.Description = formField("description");
    Form.Separator = formField("separator");
    Form.LinkAccessory = props => h("form-link", props);
    Form.DropdownItem = Form.Dropdown.Item;
    Form.DropdownSection = Form.Dropdown.Section;
    Form.TagPickerItem = Form.TagPicker.Item;

    function dateWire(date, type) {
      if (date == null) return undefined;
      if (!(date instanceof Date) || !Number.isFinite(+date)) throw new Error("Invalid date");
      return type === "date" ? date.toISOString().slice(0, 10) : date.toISOString();
    }
    function dateSchema(props) {
      const type = props.type ?? DateType.DateTime;
      return { type, min: dateWire(props.min, type), max: dateWire(props.max, type) };
    }
    function dateFrom(value, schema) {
      if (!value) return null;
      const date = new Date(schema.type === "date" ? value + "T00:00:00.000Z" : value);
      if (schema.type === "date") fullDays.add(date);
      return date;
    }

    const formValues = new Map();
    let activeFields;
    function formProjection(form, id) {
      const saved = formValues.get(id) ?? new Map();
      formValues.set(id, saved);
      const fields = new Map();
      const wire = [];
      let panel;
      const options = (node, group) => visible(node).flatMap(child => {
        if (child.type === "field-group" && group === undefined) return options(child, child.props.title ?? "");
        if (child.type !== "field-option") throw new Error("Unsupported Form child");
        return [{ value: child.props.value, title: child.props.title, group }];
      });
      for (const [index, node] of visible(form).entries()) {
        if (node.type === "panel" && !panel) { panel = node; continue; }
        if (node.type !== "field") throw new Error("Expected Form field");
        const p = node.props;
        const passive = ["description", "separator"].includes(p.kind);
        const key = passive ? "display:" + index : p.id;
        if (typeof key !== "string" || fields.has(key)) throw new Error("Invalid Form id");
        fields.set(key, p);
        const date = p.kind === "date" ? dateSchema(p) : undefined;
        const value = p.value !== undefined ? p.value : saved.has(key) ? saved.get(key) : p.defaultValue;
        const choice = ["dropdown", "tags"].includes(p.kind) ? options(node) : undefined;
        let rendered = passive || ["password", "file"].includes(p.kind) ? undefined : date ? dateWire(value, date.type) : value ?? undefined;
        if (choice && p.kind === "dropdown") {
          rendered = choice.some(option => option.value === rendered) ? rendered : (p.value === undefined && !saved.has(key) ? choice[0]?.value : undefined);
        } else if (choice && p.kind === "tags" && Array.isArray(rendered)) {
          rendered = rendered.filter(tag => choice.some(option => option.value === tag));
        }
        const accessory = p.accessory?.type === Form.LinkAccessory ? p.accessory.props : undefined;
        const filePicker = p.kind === "file" && grants.has("files.select")
          ? { files: p.canChooseFiles !== false, directories: p.canChooseDirectories === true, multiple: p.allowMultipleSelection !== false }
          : undefined;
        wire.push({ filePicker, id: key, kind: p.kind, title: p.kind === "checkbox" ? p.label ?? p.title : p.title,
          placeholder: p.placeholder, info: p.text ?? p.info, autoFocus: p.autoFocus,
          error: p.kind === "password" ? (p.error ? "Invalid password" : undefined) : p.error, value: rendered, date, options: choice,
          link: accessory?.target, linkText: accessory?.text, observesChange: typeof p.onChange === "function",
          focusRequest: passive || (p.kind === "file" && !filePicker) ? undefined : node.focusRequest,
          observesBlur: typeof p.onBlur === "function", observesFocus: typeof p.onFocus === "function" });
      }
      for (const key of saved.keys()) if (!fields.has(key)) saved.delete(key);
      activeFields = { fields, saved, wire };
      for (const field of wire) {
        const p = fields.get(field.id);
        if (["password", "description", "separator"].includes(field.kind) || (field.kind === "file" && !field.filePicker)) continue;
        bind("edit:" + field.id, value => {
          const typed = field.date ? dateFrom(value, field.date) : value;
          if (p.value === undefined) saved.set(field.id, typed);
          return p.onChange?.(typed);
        });
        const eventFor = value => ({ target: { value: field.date ? dateFrom(value, field.date) : value } });
        bind("blur:" + field.id, value => p.onBlur?.(eventFor(value)));
        bind("focus:" + field.id, value => p.onFocus?.(eventFor(value)));
      }
      return { panel, form: { fields: wire } };
    }

    function submitForm(callback, values) {
      if (!activeFields || activeFields.wire.some(field => field.kind !== "password" && field.error)) return;
      const applied = Object.fromEntries(activeFields.wire.filter(field => !["description", "separator"].includes(field.kind))
        .map(field => [field.id, field.kind === "file" ? (field.filePicker ? values[field.id] : []) : field.date ? dateFrom(values[field.id], field.date) : values[field.id]]));
      return callback?.(applied);
    }
    """#
    static let utils = #"""
    import { useState as useFormState, useRef as useFormRef } from "react";
    export const FormValidation = Object.freeze({ Required: "required" });
    export function useForm({ onSubmit, initialValues = {}, validation = {} }) {
      const [initial] = useFormState(() => ({ ...initialValues }));
      const [values, update] = useFormState(() => ({ ...initial }));
      const [errors, setErrors] = useFormState({});
      const handles = useFormRef(new Map()).current;
      const refs = useFormRef(new Map()).current;
      const focus = key => handles.get(key)?.focus();
      const message = (key, value) => {
        const rule = Object.hasOwn(validation, key) ? validation[key] : undefined;
        if (typeof rule === "function") return rule(value);
        if (rule === FormValidation.Required && (value == null || value === "" || Array.isArray(value) && !value.length))
          return "The item is required";
      };
      function setValue(key, value) { update(old => ({ ...old, [key]: value })); }
      function setValidationError(key, error) { setErrors(old => ({ ...old, [key]: error })); }
      const itemProps = new Proxy(Object.create(null), {
        get(_, key) {
          if (typeof key !== "string") return undefined;
          if (!refs.has(key)) refs.set(key, node => {
            if (node) handles.set(key, node); else handles.delete(key);
          });
          return { id: key, ref: refs.get(key), value: Object.hasOwn(values, key) ? values[key] : undefined,
            error: Object.hasOwn(errors, key) ? errors[key] : undefined,
            onChange(value) { setValue(key, value); if (errors[key]) setValidationError(key, undefined); },
            onBlur(event) { setValidationError(key, message(key, event?.target?.value)); },
          };
        },
      });
      return { itemProps, values, setValue, setValidationError, focus,
        reset(next = initial) { update({ ...next }); setErrors({}); },
        handleSubmit(submitted) {
          const failures = Object.keys(validation).map(key => [key, message(key, submitted[key])]).filter(pair => !!pair[1]);
          setErrors(Object.fromEntries(failures));
          if (failures.length) { focus(failures[0][0]); return false; }
          return onSubmit(submitted);
        },
      };
    }
    """#
}
