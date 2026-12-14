enum MacOSReviewedRaycastFormAdapter {
    static let source = source(for: .node)
    static func source(for profile: MacOSNodeSemantics) -> String {
    #"""
    const trialForm = \#(profile.usesTinycastHostSemantics);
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
    const formStorage = grants.has("cache.write")
      ? new (require("./cache.js").Cache)({ namespace: "keylane.form-values", capacity: 8192 })
      : undefined;
    const formStorageKey = (field, key) => {
      if (!formStorage || field.storeValue !== true ||
          !["text", "area", "checkbox", "dropdown", "tags", "date"].includes(field.kind)) return;
      const command = host.identity?.entryPointName;
      if (typeof command !== "string" || !command) return;
      const id = JSON.stringify([command, field.kind, key]);
      if (new TextEncoder().encode(id).length <= 128) return id;
    };
    function restoreFormValue(key, field, date, choice) {
      if (!key) return undefined;
      try {
        const value = JSON.parse(formStorage.__keylanePeek(key));
        switch (field.kind) {
          case "text": case "area":
            if (typeof value === "string" && new TextEncoder().encode(value).length <= (field.kind === "text" ? 1024 : 4096)) return value;
            break;
          case "checkbox": if (typeof value === "boolean") return value; break;
          case "dropdown": if (choice.some(option => option.value === value)) return value; break;
          case "tags":
            if (Array.isArray(value) && value.length <= 16 && new Set(value).size === value.length &&
                value.every(tag => choice.some(option => option.value === tag))) return value;
            break;
          case "date": {
            if (value === "") return null;
            if (typeof value !== "string") break;
            const decoded = dateFrom(value, date);
            if (Number.isFinite(+decoded) && dateWire(decoded, date.type) === value &&
                (date.min == null || value >= date.min) && (date.max == null || value <= date.max)) return decoded;
            break;
          }
        }
      } catch { /* An invalid or evicted value falls back to the declared default. */ }
    }
    let activeFields, nextFormSubmit = 0, nextSecureMount = 0;
    const recordedFormSubmits = new Map();
    function formProjection(form, id) {
      const saved = formValues.get(id) ?? new Map();
      formValues.set(id, saved);
      const fields = new Map();
      const wire = [];
      const storageKeys = new Map();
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
        const choice = ["dropdown", "tags"].includes(p.kind) ? options(node) : undefined;
        const storageKey = formStorageKey(p, key);
        if (storageKey) storageKeys.set(key, storageKey);
        const controlled = p.value !== undefined;
        const defaultValue = p.kind === "checkbox" ? false : p.kind === "tags" || p.kind === "file" ? [] : p.kind === "date" ? null : "";
        // Restore trial drafts once per mount. A reused field identifier must
        // not carry edits between a secure field and a non-secure one.
        if (trialForm && !passive && (!node.formSeed || node.formSeed.key !== key || node.formSeed.kind !== p.kind)) {
          saved.delete(key);
          const restored = controlled ? undefined : restoreFormValue(storageKey, p, date, choice);
          node.formSeed = { key, kind: p.kind, mount: p.kind === "password" ? ++nextSecureMount : undefined,
            initial: p.kind === "file" ? undefined :
            controlled ? p.value : restored !== undefined ? restored : p.defaultValue ?? defaultValue };
        }
        if (!trialForm && !node.formSeed && !passive) node.formSeed = {
          initial: ["password", "file"].includes(p.kind) ? undefined : p.defaultValue !== undefined ? p.defaultValue :
            controlled ? p.value : p.kind === "dropdown" ? "" : undefined
        };
        const restored = trialForm || controlled || saved.has(key) ? undefined : restoreFormValue(storageKey, p, date, choice);
        let value = controlled ? p.value : saved.has(key) ? saved.get(key) : restored !== undefined ? restored : node.formSeed?.initial;
        const sameValue = (left, right) => {
          if (left instanceof Date && right instanceof Date) return left.getTime() === right.getTime();
          if (Array.isArray(left) && Array.isArray(right)) return left.length === right.length && left.every((item, index) => item === right[index]);
          return left === right;
        };
        const resetRequest = passive || (p.kind === "file" && !grants.has("files.select")) ? undefined : node.resetRequest;
        if (resetRequest && node.formSeed.appliedReset !== resetRequest) {
          node.formSeed.appliedReset = resetRequest;
          if (trialForm && p.kind === "password") {
            // Reset the native draft without echoing a user edit or firing onChange.
            if (!controlled) node.formSeed.initial = value = p.defaultValue ?? "";
          } else if (p.kind !== "password") {
            // The mount seed keeps edits stable, but a reset uses the current declaration.
            // File references must only come from an authorized native selection.
            let reset = p.kind === "file" ? [] : p.defaultValue ?? defaultValue;
            if (p.kind === "dropdown" && !choice.some(option => option.value === reset)) reset = "";
            if (p.kind === "tags") reset = Array.isArray(reset) ? reset.filter(tag => choice.some(option => option.value === tag)) : [];
            if (date && reset != null) {
              try {
                const encoded = dateWire(reset, date.type);
                if ((date.min != null && encoded < date.min) || (date.max != null && encoded > date.max)) reset = null;
              } catch { reset = null; }
            }
            const changed = !sameValue(value ?? defaultValue, reset);
            if (!controlled) { saved.set(key, reset); value = reset; }
            if (p.onChange && changed) afterProjection.push(() => p.onChange(reset));
          }
        }
        let rendered = passive || ["password", "file"].includes(p.kind) ? undefined : date ? dateWire(value, date.type) : value ?? undefined;
        if (choice && p.kind === "dropdown") {
          rendered = rendered === "" || choice.some(option => option.value === rendered) ? rendered : (p.value === undefined && !saved.has(key) ? choice[0]?.value : undefined);
        } else if (choice && p.kind === "tags" && Array.isArray(rendered)) {
          rendered = rendered.filter(tag => choice.some(option => option.value === tag));
        }
        const accessory = p.accessory?.type === Form.LinkAccessory ? p.accessory.props : undefined;
        const filePicker = p.kind === "file" && grants.has("files.select")
          ? { files: p.canChooseFiles !== false, directories: p.canChooseDirectories === true, multiple: p.allowMultipleSelection !== false }
          : undefined;
        wire.push({ filePicker, id: key, kind: p.kind, title: p.kind === "checkbox" ? p.label ?? p.title : p.title,
          checkboxGroupTitle: p.kind === "checkbox" && p.label ? p.title : undefined,
          placeholder: p.placeholder, info: p.text ?? p.info, autoFocus: p.autoFocus,
          secure: trialForm && p.kind === "password" ? { mount: node.formSeed.mount, seed: value ?? "", controlled } : undefined,
          error: p.kind === "password" ? (p.error ? "Invalid password" : undefined) : p.error, value: rendered, date, options: choice,
          link: accessory?.target, linkText: accessory?.text, observesChange: typeof p.onChange === "function",
          resetRequest, enableMarkdown: p.kind === "area" && p.enableMarkdown === true ? true : undefined,
          focusRequest: passive || (p.kind === "file" && !filePicker) ? undefined : node.focusRequest,
          observesBlur: typeof p.onBlur === "function", observesFocus: typeof p.onFocus === "function" });
      }
      for (const key of saved.keys()) if (!fields.has(key)) saved.delete(key);
      activeFields = { wire, storageKeys };
      for (const field of wire) {
        const p = fields.get(field.id);
        if (field.secure) {
          if (field.observesChange) bind("edit:" + field.id, value => p.onChange(value));
          const eventFor = value => ({ target: { value: field.secure.controlled ? field.secure.seed : value } });
          if (field.observesBlur) bind("blur:" + field.id, value => p.onBlur(eventFor(value)));
          if (field.observesFocus) bind("focus:" + field.id, value => p.onFocus(eventFor(value)));
          continue;
        }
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
      const accessory = form.props.searchBarAccessory?.type === Form.LinkAccessory
        ? form.props.searchBarAccessory.props : undefined;
      return { panel, form: { fields: wire, linkAccessory: accessory && { target: accessory.target, text: accessory.text } } };
    }

    function submitForm(callback, values) {
      if (!activeFields || activeFields.wire.some(field => field.kind !== "password" && field.error)) return;
      const applied = Object.fromEntries(activeFields.wire.filter(field => !["description", "separator"].includes(field.kind))
        .map(field => [field.id, field.kind === "file" ? (field.filePicker ? values[field.id] : []) : field.date ? dateFrom(values[field.id], field.date) : values[field.id]]));
      if (typeof callback !== "function") return;
      // Capture tag order before a submit callback can mutate the array. Commit only on success.
      const remember = [...activeFields.storageKeys].map(([id, key]) => {
        const value = values[id];
        return [key, Array.isArray(value) ? value.slice() : value];
      });
      const revision = ++nextFormSubmit;
      const result = callback(applied);
      const store = accepted => {
        if (accepted !== false) for (const [key, value] of remember) {
          if ((recordedFormSubmits.get(key) ?? 0) > revision) continue;
          try {
            formStorage.set(key, JSON.stringify(value));
            recordedFormSubmits.set(key, revision);
          } catch { /* Quotas do not block form submission. */ }
        }
        return accepted;
      };
      return result && typeof result.then === "function" ? Promise.resolve(result).then(store) : store(result);
    }
    """#
    }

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
