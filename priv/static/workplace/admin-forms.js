import {askConfirmation} from "./confirmation.js";
import {t} from "./translations.js";
const graphemes = globalThis.Intl?.Segmenter && new Intl.Segmenter("ru", {granularity: "grapheme"});
let guardPopState;

export function guardAdminHistory(event) {
  guardPopState?.(event);
}

function checkBrandLength(field) {
  const size = graphemes ? Array.from(graphemes.segment(field.value)).length : [...field.value].length;
  const limit = Number(field.dataset.brandLimit);
  const counter = document.getElementById(field.dataset.brandCounter);
  if (counter) counter.textContent = `${size} / ${limit}`;
  if (size > limit && field.value !== field.dataset.brandLegacy) {
    field.setAttribute("aria-invalid", "true");
  } else {
    field.removeAttribute("aria-invalid");
  }
}

export const adminForms = {
  mounted() {
    this.dirty = new Set();
    this.isEditor = (form) => form?.matches('[data-admin-editor]');
    this.onInput = (event) => {
      const form = event.target.form;
      if (this.isEditor(form)) this.dirty.add(form.id);
      if (event.target.dataset.brandLimit) checkBrandLength(event.target);
    };
    this.onOpenDialog = async event => {
      const button = event.target.closest("[data-open-admin-dialog]");
      if (!button) return;
      const dialog = document.getElementById(button.dataset.openAdminDialog);
      if (!(dialog instanceof HTMLDialogElement) || !this.el.contains(dialog)) return;
      if (!dialog.hasAttribute("data-action-confirmation")) {
        dialog.showModal();
        return;
      }
      const action = dialog.querySelector("button[phx-click]");
      const accepted = await askConfirmation(dialog.querySelector("h3").textContent, {
        description: Array.from(dialog.querySelectorAll("p"), p => p.textContent).join("\n\n"),
        action:action.textContent.trim(), cancel:dialog.querySelector("form button").textContent.trim(),
        signal:this.confirmAbort.signal
      });
      if (accepted && action.isConnected && !action.disabled) action.click();
    };
    this.el.addEventListener("click", this.onOpenDialog);
    this.onCopy = async (event) => {
      const button = event.target.closest("[data-copy-field]");
      if (!button) return;

      const field = document.getElementById(button.dataset.copyField);
      const feedback = (button.closest("[data-copy-group]") || this.el).querySelector("[data-copy-feedback]");
      if (!field || !feedback) return;
      try {
        await navigator.clipboard.writeText(field.value);
        feedback.textContent = t("Скопировано.");
      } catch {
        field.focus();
        field.select();
        feedback.textContent = t("Скопируйте выделенное значение.");
      }
    };
    this.el.addEventListener("click", this.onCopy);
    const confirmEditExit = async (event, message, resume) => {
      event.preventDefault();
      event.stopImmediatePropagation();
      if (await askConfirmation(t(message), {signal:this.confirmAbort.signal}) && this.el.isConnected) {
        this.dirty.clear();
        resume();
      }
    };
    this.confirmAbort = new AbortController();
    this.confirmFilterOption = event => {
      const option = event.target.closest("[data-filter-select-option]");
      if (!option?.closest("form[data-admin-filter]") || !this.hasChanges()) return;
      if (event.type === "click" && option.getAttribute("aria-selected") === "true") return;
      if (event.type === "keydown" && ![" ", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight"].includes(event.key)) return;

      confirmEditExit(event, "Сменить выборку без сохранения изменений?", () => {
        const options = [...option.closest("[role=listbox]").querySelectorAll("[data-filter-select-option]")];
        const step = {ArrowDown:1, ArrowRight:1, ArrowUp:-1, ArrowLeft:-1}[event.key] || 0;
        const chosen = options[(options.indexOf(option) + step + options.length) % options.length];
        chosen.querySelector("input")?.focus();
        chosen.click();
      });
    };
    this.onNavigate = (event) => {
      if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      const form = event.target.closest("[data-admin-edit-change]")?.form;
      if (this.isEditor(form)) this.dirty.add(form.id);
      const link = event.target.closest('a[data-phx-link]');
      if (!link || !this.hasChanges()) return;
      // Escape can dispatch the close link after a select has released focus.
      // Keep the confirmation portal inside the native modal's top layer.
      if (link.closest("dialog:modal")) link.focus({preventScroll:true});
      confirmEditExit(event, "Перейти без сохранения изменений?", () => link.click());
    };
    this.filterValues = new WeakMap();
    this.rememberFilter = (event) => {
      const input = event.target;
      if (input.form?.matches("[data-admin-filter]")) this.filterValues.set(input, input.value);
    };
    this.confirmFilter = (event) => {
      const input = event.target;
      if (!input.form?.matches("[data-admin-filter]") || !this.hasChanges()) return;
      const proposed = input.value;
      const previous = this.filterValues.get(input) ?? input.defaultValue;
      input.value = previous;
      if (proposed === previous) {
        event.stopImmediatePropagation();
        return;
      }
      confirmEditExit(event, "Сменить выборку без сохранения изменений?", () => {
        input.value = proposed;
        this.filterValues.set(input, proposed);
        input.dispatchEvent(new Event("input", {bubbles:true}));
        input.dispatchEvent(new Event("change", {bubbles:true}));
      });
    };
    this.onUnload = (event) => {
      if (!this.hasChanges()) return;
      event.preventDefault();
      event.returnValue = "";
    };
    this.rememberLocation = () => {
      this.location = location.href;
      this.position = history.state?.position ?? 0;
      this.navigationIndex = window.navigation?.currentEntry?.index;
    };
    this.rememberLocation();
    this.onHistory = async event => {
      if (this.restoreDelta) {
        event.stopImmediatePropagation();
        const delta = this.restoreDelta;
        this.restoreDelta = null;
        if (await askConfirmation(t("Перейти без сохранения изменений?"), {signal:this.confirmAbort.signal}) && this.el.isConnected) {
          this.dirty.clear();
          history.go(delta);
        }
        return;
      }
      if (!this.hasChanges() || location.href === this.location) return;

      const nextIndex = window.navigation?.currentEntry?.index;
      const delta = Number.isInteger(nextIndex) && Number.isInteger(this.navigationIndex)
        ? nextIndex - this.navigationIndex
        : Math.sign((event.state?.position ?? 0) - this.position);
      if (!delta) return;
      event.stopImmediatePropagation();
      this.restoreDelta = delta;
      history.go(-delta);
    };
    guardPopState = this.onHistory;
    window.addEventListener("phx:navigate", this.rememberLocation);
    this.el.addEventListener("focusin", this.rememberFilter);
    this.el.addEventListener("click", this.confirmFilterOption, true);
    this.el.addEventListener("keydown", this.confirmFilterOption, true);
    this.el.addEventListener("input", this.confirmFilter, true);
    this.el.addEventListener("change", this.confirmFilter, true);
    this.el.addEventListener("input", this.onInput);
    this.el.addEventListener("change", this.onInput);
    this.el.addEventListener("click", this.onNavigate, true);
    window.addEventListener("beforeunload", this.onUnload);
    this.handleEvent("admin:saved", ({ id, reset }) => {
      this.dirty.delete(id);
      if (reset) document.getElementById(id)?.reset();
    });
    this.handleEvent("admin:invalid", ({ id }) => {
      requestAnimationFrame(() => document.getElementById(id)?.querySelector('[aria-invalid="true"]')?.focus());
    });
  },

  hasChanges() {
    return [...this.dirty].some((id) => document.getElementById(id));
  },

  destroyed() {
    this.confirmAbort.abort();
    this.el.removeEventListener("focusin", this.rememberFilter);
    this.el.removeEventListener("click", this.confirmFilterOption, true);
    this.el.removeEventListener("keydown", this.confirmFilterOption, true);
    this.el.removeEventListener("input", this.confirmFilter, true);
    this.el.removeEventListener("change", this.confirmFilter, true);
    this.el.removeEventListener("input", this.onInput);
    this.el.removeEventListener("change", this.onInput);
    this.el.removeEventListener("click", this.onNavigate, true);
    this.el.removeEventListener("click", this.onOpenDialog);
    this.el.removeEventListener("click", this.onCopy);
    window.removeEventListener("beforeunload", this.onUnload);
    window.removeEventListener("phx:navigate", this.rememberLocation);
    if (guardPopState === this.onHistory) guardPopState = null;
  }
};
