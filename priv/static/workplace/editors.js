import {clearDrafts} from "./comment-draft.js";
import {phoneValue} from "./phone-field.js";
import {askConfirmation} from "./confirmation.js";
import {t} from "./translations.js";

// A LiveView patch can change defaultValue while a draft is being edited.
// Keep the original values in memory, scoped to this DOM instance and object.
const editors = new WeakMap();
const selector = "form[data-admin-editor]";
const ignored = new Set(["key", "revision", "confirmation", "_csrf_token", "query", "values[service_query]", "entry[service_query]", "w[service_query]"]);

function values(form) {
  const fields = [];
  for (const field of form.elements) {
    if (!field.name || ignored.has(field.name) || field.matches("button, fieldset, [data-editor-ignore]")) continue;
    if (field.matches("[type=checkbox], [type=radio]") && !field.checked) continue;
    fields.push([field.name, field.type === "tel" ? phoneValue(field.value) : field.value]);
  }
  return JSON.stringify([fields, form.dataset.editorSelection]);
}

// Preview may replace a form temporarily. Its dialog lives until the operation ends.
function owner(form) {
  return form.hasAttribute("data-editor-preview") ? form.closest("dialog") : form;
}

function start(form) {
  const state = {key:form.dataset.editorKey, initial:values(form), touched:false};
  editors.set(owner(form), state);
  return state;
}

function sync(form) {
  let state = editors.get(owner(form));
  if (!state || state.key !== form.dataset.editorKey) state = start(form);
  const dirty = form.dataset.serverDirty === "true" || state.touched && values(form) !== state.initial;
  form.toggleAttribute("data-dirty", dirty);
  form.dispatchEvent(new CustomEvent("editor:change", {detail:{dirty}, bubbles:true}));
}

export function saved(form) {
  if (!form) return;
  start(form);
  form.removeAttribute("data-dirty");
  form.dispatchEvent(new CustomEvent("editor:change", {detail:{dirty:false}, bubbles:true}));
}

function drafts(root, keepComment = false) {
  return [...root.querySelectorAll("[data-dirty]")].filter(node =>
    !(keepComment && node.hasAttribute("data-draft")));
}

export function hasChanges(root) {
  return drafts(root).length > 0;
}

function locationExit(dialog, form, signal) {
  return new Promise(resolve => {
    const listeners = new AbortController();
    const options = {signal: listeners.signal};
    const finish = ok => {
      listeners.abort();
      dialog.close();
      resolve(ok);
    };
    signal.addEventListener("abort", () => finish(false), options);
    dialog.addEventListener("cancel", () => finish(false), options);
    dialog.querySelector("[data-stay]").addEventListener("click", () => finish(false), options);
    dialog.querySelector("[data-discard]").addEventListener("click", () => finish(true), options);
    dialog.querySelector("[data-save]").addEventListener("click", () => {
      dialog.close();
      if (!form.reportValidity()) {
        finish("invalid");
        return;
      }
      for (const result of ["saved", "invalid"]) {
        window.addEventListener("phx:editor:" + result, event => {
          if (event.detail.id === form.id) finish(result);
        }, options);
      }
      form.requestSubmit();
    }, options);
    dialog.showModal();
  });
}

let asking = false;
export async function confirmExit(event, root, resume, message, keepComment = false) {
  const pending = drafts(root, keepComment);
  if (!pending.length) return;
  event.preventDefault();
  event.stopImmediatePropagation();
  if (asking) return;
  asking = true;
  const focused = document.activeElement;
  const controller = new AbortController();
  const identities = pending.map(node => node.dataset.editorKey ?? node.dataset.draft);
  const observer = new MutationObserver(() => {
    if (pending.some((node, i) => !node.isConnected ||
        (node.dataset.editorKey ?? node.dataset.draft) !== identities[i])) controller.abort();
  });
  observer.observe(document.body, {subtree:true, childList:true, attributes:true,
    attributeFilter:["data-editor-key", "data-draft"]});
  if (root.matches?.("dialog:modal") && !root.contains(focused)) {
    root.querySelector("[data-group-close]")?.focus({preventScroll:true});
  }
  try {
    const dialog = pending.length === 1 && pending[0].matches(selector)
      && document.getElementById(pending[0].dataset.editorLeave ?? "location-leave");
    const ok = dialog ? await locationExit(dialog, pending[0], controller.signal) : await askConfirmation(t(message || "Выйти без сохранения?"), {
      signal:controller.signal, description:t("Несохранённые изменения будут потеряны."),
      cancel:t("Продолжить редактирование"), action:t("Выйти без сохранения")
    });
    if (ok === "invalid") return;
    if (!ok) {
      if (focused?.isConnected) focused.focus({preventScroll:true});
      return;
    }
    // Saving a location dialog already closes it through a server patch.
    if (ok === "saved" && pending[0].closest("dialog.studio-location-editor")) return;
    if (controller.signal.aborted || !root.isConnected || pending.some(node => !node.isConnected)) return;
    for (const node of pending) {
      node.dispatchEvent(new Event("work:discard", {bubbles:true}));
      if (node.matches(selector)) saved(node);
      else node.removeAttribute("data-dirty");
    }
    resume();
  } finally {
    observer.disconnect();
    asking = false;
  }
}

function installHistory() {
  let href, position, index, restoring;
  function remember() {
    href = location.href;
    position = history.state?.position ?? 0;
    index = window.navigation?.currentEntry?.index;
  }
  remember();
  window.addEventListener("phx:navigate", remember);
  window.addEventListener("popstate", event => {
    if (restoring) {
      const delta = restoring;
      restoring = null;
      confirmExit(event, document, () => history.go(delta));
      return;
    }
    if (location.href === href || !hasChanges(document)) return;
    const next = window.navigation?.currentEntry?.index;
    const delta = Number.isInteger(next) && Number.isInteger(index)
      && next !== index ? next - index : Math.sign((event.state?.position ?? 0) - position);
    if (!delta) return;
    event.stopImmediatePropagation();
    restoring = delta;
    history.go(-delta);
  }, true);
  window.addEventListener("beforeunload", event => {
    if (!hasChanges(document)) return;
    event.preventDefault();
    event.returnValue = "";
  });
}

export function reconcileEditors(root) {
  if (root.matches(selector)) sync(root);
  root.querySelectorAll(selector).forEach(sync);
}

function focusSectionError(form) {
  const error = form.querySelector('[aria-invalid="true"], [data-error-id], .ritmica-field-error')
    || form.querySelector('.service-editor [role=alert]:not([hidden])');
  if (!error) return false;

  error.dispatchEvent(new Event("ritmica:reveal-error", {bubbles: true}));
  let panel = error.closest(".work-disclosure-content");
  while (panel) {
    const item = panel.closest(".work-disclosure-item");
    const trigger = item?.querySelector(":scope > details");
    if (trigger) trigger.open = true;
    panel = item?.parentElement.closest(".work-disclosure-content");
  }

  const target = error.querySelector("[contenteditable=true]") || error;
  if (target.tabIndex < 0) target.tabIndex = -1;
  if (!target.getClientRects().length) return false;
  target.scrollIntoView({block: "center"});
  target.focus({preventScroll: true});
  return true;
}

export function installEditors() {
  // The server revoked this session. A cancelled unload must not expose the old page.
  window.addEventListener("phx:workplace:expired", () => {
    clearDrafts();
    document.body.replaceChildren();
  });
  installHistory();
  reconcileEditors(document.body);
  // Rich text, phone masks and galleries can initialise after the first patch.
  function begin(event) {
    const form = event.target.closest(selector);
    if (form && !editors.get(owner(form))?.touched) {
      const state = start(form);
      state.touched = true;
    }
  }
  for (const name of ["pointerdown", "focusin", "beforeinput", "keydown"]) {
    document.addEventListener(name, begin, true);
  }
  function input(event) {
    const form = event.target.form;
    if (form?.matches(selector)) {
      const state = editors.get(owner(form)) || start(form);
      state.touched = true;
      sync(form);
    }
  }
  document.addEventListener("input", input, true);
  document.addEventListener("change", input, true);
  document.addEventListener("click", event => {
    if (event.defaultPrevented || event.button || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    const link = event.target.closest("a[href]:not([target=_blank]):not([download]),[data-group-close],[data-close-visit],[data-editor-exit]");
    if (!link) return;
    const root = link.closest("[data-editor-exit]")?.closest("form") || link.closest("dialog") || document;
    confirmExit(event, root, () => link.click(), null, !!link.closest(".work-visit-tabs"));
  }, true);
  document.addEventListener("submit", event => {
    if (event.target.matches("form[data-admin-editor].phx-submit-loading")) {
      event.preventDefault();
      event.stopImmediatePropagation();
    }
  }, true);
  window.addEventListener("phx:editor:saved", ({detail:{id, reset, focus}}) => {
    const form = document.getElementById(id);
    if (reset) form?.reset();
    saved(form);
    if (focus) form?.querySelector(focus)?.focus();
  });
  window.addEventListener("phx:editor:invalid", ({detail:{id}}) => {
    requestAnimationFrame(() => {
      const form = document.getElementById(id);
      if (form?.querySelector("[data-location-editor], .service-editor") && focusSectionError(form)) return;
      const target = form?.querySelector('[aria-invalid="true"]') || form?.querySelector('[role="alert"]');
      if (!target) return;
      if (target.tabIndex < 0) target.tabIndex = -1;
      target.focus();
    });
  });
}

// A successful row save must leave drafts in the other tabs dirty.
export const settingsAutosave = {
  mounted() {
    const form = this.el.closest("form");
    const pending = new Set();
    const timers = new Map();
    const save = field => {
      const {name, value} = field;
      const state = editors.get(form);
      if (!name || !state || field.readOnly || pending.has(name)) return;
      const normalize = raw => field.type === "tel" ? phoneValue(raw) : raw;
      const original = JSON.parse(state.initial)[0].find(([key]) => key === name);
      if (!original || original[1] === normalize(value)) return;
      const status = field.closest(".settings-row").querySelector("[role=status]");
      function show(kind, symbol) {
        clearTimeout(timers.get(name));
        status.className = kind;
        status.title = status.dataset[kind] || "";
        status.setAttribute("aria-label", status.title);
        status.textContent = symbol;
      }
      show("saving", "…");
      pending.add(name);
      this.pushEventTo(this.el, "autosave", {name, value: normalize(value)}, ({ok}) => {
        pending.delete(name);
        if (!form.isConnected || state !== editors.get(form)) return;
        if (ok) {
          this.lastSaved = {name, status, normalize};
          const snapshot = JSON.parse(state.initial);
          snapshot[0].find(([key]) => key === name)[1] = normalize(value);
          state.initial = JSON.stringify(snapshot);
          sync(form);
        }
        const current = form.elements.namedItem(name);
        if (current && current.value !== value) {
          show("", "");
          if (current !== document.activeElement) save(this.el.querySelector("input:checked[name='" + name + "']") || current);
          return;
        }
        show(ok ? "saved" : "failed", ok ? "✓" : "!");
        if (ok) timers.set(name, setTimeout(() => show("", ""), 3000));
      });
    };
    this.el.addEventListener("input", event => {
      const status = event.target.closest(".settings-row")?.querySelector("[role=status]");
      if (status && !pending.has(event.target.name)) {
        status.textContent = "";
        status.title = "";
        status.removeAttribute("aria-label");
        status.className = "";
      }
    });
    this.el.addEventListener("change", event => save(event.target));
    this.el.addEventListener("keydown", event => {
      if (event.key === "Enter" && event.target.matches("input:not([type=radio])") && !event.isComposing) {
        event.preventDefault();
        event.target.blur();
        save(event.target);
      }
    });
    this.timers = timers;
  },
  beforeUpdate() {
    const form = this.el.closest("form");
    this.previous = this.lastSaved && form.elements.namedItem(this.lastSaved.name)?.value;
  },
  updated() {
    // Undo and server-side normalization may change the saved value in a patch.
    if (!this.lastSaved) return;
    const {name, status, normalize} = this.lastSaved;
    const form = this.el.closest("form");
    const state = editors.get(form);
    const current = form.elements.namedItem(name)?.value;
    if (!state || current == null || this.previous == null || current === this.previous) return;
    const snapshot = JSON.parse(state.initial);
    const original = snapshot[0].find(([key]) => key === name);
    if (!original || original[1] !== normalize(this.previous)) return;
    original[1] = normalize(current);
    state.initial = JSON.stringify(snapshot);
    this.lastSaved = null;
    status.className = "";
    status.textContent = "";
    status.removeAttribute("aria-label");
    status.title = "";
    sync(form);
  },
  destroyed() {
    for (const timer of this.timers.values()) clearTimeout(timer);
  }
};
