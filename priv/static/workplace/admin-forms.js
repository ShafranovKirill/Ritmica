import {confirmExit, hasChanges} from "./editors.js";
import {askConfirmation} from "./confirmation.js";
import {t} from "./translations.js";
const graphemes = globalThis.Intl?.Segmenter && new Intl.Segmenter("ru", {granularity: "grapheme"});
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

export const headerTabs = {
  mounted() {
    this.header = this.el.closest("header");
    this.workspace = this.header.parentElement;
    this.resize = new ResizeObserver(() => this.updated());
    this.resize.observe(this.header);
    this.updated();
  },

  updated() {
    this.workspace.style.setProperty("--page-header-height", this.header.offsetHeight + "px");
    const current = this.el.querySelector("[aria-current=page]");
    if (!current || (this.current === current.href && this.width === this.el.clientWidth)) return;
    this.current = current.href;
    this.width = this.el.clientWidth;
    const tab = current.getBoundingClientRect();
    const nav = this.el.getBoundingClientRect();
    if (tab.left < nav.left || tab.right > nav.right) {
      this.el.scrollLeft += tab.left - nav.left - (nav.width - tab.width) / 2;
    }
  },

  destroyed() {
    this.resize.disconnect();
    this.workspace.style.removeProperty("--page-header-height");
  }
};

export const adminForms = {
  mounted() {
    this.onInput = (event) => {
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
    this.confirmAbort = new AbortController();
    this.confirmFilterOption = event => {
      const option = event.target.closest("[data-filter-select-option]");
      if (!option?.closest("form[data-admin-filter]") || !hasChanges(this.el)) return;
      if (event.type === "click" && option.getAttribute("aria-selected") === "true") return;
      if (event.type === "keydown" && ![" ", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight"].includes(event.key)) return;

      confirmExit(event, this.el, () => {
        const options = [...option.closest("[role=listbox]").querySelectorAll("[data-filter-select-option]")];
        const step = {ArrowDown:1, ArrowRight:1, ArrowUp:-1, ArrowLeft:-1}[event.key] || 0;
        const chosen = options[(options.indexOf(option) + step + options.length) % options.length];
        chosen.querySelector("input")?.focus();
        chosen.click();
      });
    };
    this.filterValues = new WeakMap();
    this.rememberFilter = (event) => {
      const input = event.target;
      if (input.form?.matches("[data-admin-filter]")) this.filterValues.set(input, input.value);
    };
    this.confirmFilter = (event) => {
      const input = event.target;
      if (!input.form?.matches("[data-admin-filter]") || !hasChanges(this.el)) return;
      const proposed = input.value;
      const previous = this.filterValues.get(input) ?? input.defaultValue;
      input.value = previous;
      if (proposed === previous) {
        event.stopImmediatePropagation();
        return;
      }
      confirmExit(event, this.el, () => {
        input.value = proposed;
        this.filterValues.set(input, proposed);
        input.dispatchEvent(new Event("input", {bubbles:true}));
        input.dispatchEvent(new Event("change", {bubbles:true}));
      });
    };
    this.el.addEventListener("focusin", this.rememberFilter);
    this.el.addEventListener("click", this.confirmFilterOption, true);
    this.el.addEventListener("keydown", this.confirmFilterOption, true);
    this.el.addEventListener("input", this.confirmFilter, true);
    this.el.addEventListener("change", this.confirmFilter, true);
    this.el.addEventListener("input", this.onInput);
    this.el.addEventListener("change", this.onInput);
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
    this.el.removeEventListener("click", this.onOpenDialog);
    this.el.removeEventListener("click", this.onCopy);
  }
};
