import {t} from "./translations.js";
// Survives a LiveView remount in this tab while a submitted form awaits its reply.
let pendingEntry;

export const bookingEditor = {
  mounted() {
    this.scope = JSON.stringify([this.el.dataset.actor, location.pathname, location.search]);
    if (pendingEntry?.scope !== this.scope) pendingEntry = null;
    this.handleEvent("journal:entry-result", ({key}) => {
      if (pendingEntry?.payload.key === key) pendingEntry = null;
    });
    this.onClick = event => {
      const tab = event.target.closest("[data-booking-tab]");
      if (tab) this.selectPanel(tab.dataset.bookingTab);
      if (event.target.closest("[data-booking-submit]")) this.checkBooking(event);
    };
    this.onKeydown = event => {
      const tab = event.target.closest("[data-booking-tab]");
      if (!tab || !["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
      const tabs = [...this.el.querySelectorAll("[data-booking-tab]")];
      let index = tabs.indexOf(tab) + (event.key === "ArrowLeft" ? -1 : 1);
      if (event.key === "Home") index = 0;
      if (event.key === "End") index = tabs.length - 1;
      const next = tabs[(index + tabs.length) % tabs.length];
      event.preventDefault();
      this.selectPanel(next.dataset.bookingTab);
      next.focus();
    };
    this.onSubmit = event => {
      if (!event.target.matches(".booking-fields")) return;
      this.checkBooking(event);
      if (event.defaultPrevented) return;
      const fields = new FormData(event.target);
      const entry = {};
      for (const [name, value] of fields) {
        const match = /^entry\[(\w+)\]$/.exec(name);
        if (match) entry[match[1]] = value;
      }
      this.retried = false;
      pendingEntry = {scope: this.scope, payload: {key: fields.get("key"), operation: fields.get("operation"), entry}};
    };
    this.onInvalid = event => {
      // A native submit can validate several hidden panels in the same pass.
      if (!event.target.closest(".booking-fields")) return;
      event.preventDefault();
      if (this.showingInvalid) return;
      this.showingInvalid = true;
      queueMicrotask(() => { this.showingInvalid = false; });
      this.selectPanel(event.target.closest("[data-booking-panel]").dataset.bookingPanel);
    };
    this.onInput = () => {
      this.el.querySelector("[data-booking-validation]").hidden = true;
    };
    this.el.addEventListener("click", this.onClick, true);
    this.el.addEventListener("keydown", this.onKeydown);
    this.el.addEventListener("submit", this.onSubmit, true);
    this.el.addEventListener("invalid", this.onInvalid, true);
    this.el.addEventListener("input", this.onInput);
    this.updated();
    this.retryPending();
  },

  disconnected() {
    this.retried = false;
  },

  reconnected() {
    this.retryPending();
  },

  retryPending() {
    if (!this.retried && pendingEntry?.scope === this.scope) {
      this.retried = true;
      this.pushEventTo(this.el, "save", pendingEntry.payload);
    }
  },

  updated() {
    if (this.source !== this.el.dataset.source) {
      this.source = this.el.dataset.source;
      this.panel = this.el.dataset.initialPanel;
    }
    this.selectPanel(this.panel);
  },

  selectPanel(panel) {
    if (this.panel !== panel) this.el.querySelector(".booking-workspace").scrollTop = 0;
    this.panel = this.el.dataset.panel = panel;
    for (const tab of this.el.querySelectorAll("[data-booking-tab]")) {
      const active = tab.dataset.bookingTab === panel;
      tab.setAttribute("aria-selected", String(active));
      tab.tabIndex = active ? 0 : -1;
    }
  },

  showIssue(panel, text, field) {
    this.selectPanel(panel);
    const message = this.el.querySelector("[data-booking-validation]");
    message.textContent = text;
    message.hidden = false;
    field?.focus();
  },

  checkBooking(event) {
    const form = this.el.querySelector(".booking-fields");
    // Run in workflow order, including empty search results with no radio inputs.
    for (const [panel, name, message] of [
      ["time", "performer", t("Выберите сотрудника.")],
      ["time", "day", t("Укажите дату записи.")],
      ["time", "time", t("Укажите время начала.")],
      ["service", "service", t("Выберите услугу.")],
      ["customer", "customer", t("Выберите клиента или создайте нового.")]
    ]) {
      const section = this.el.querySelector(`[data-booking-panel="${panel}"]`);
      if (!section) continue;
      const field = form.querySelector(`[name="entry[${name}]"]`);
      const radio = panel !== "time";
      if (radio ? form.querySelector(`input[name="entry[${name}]"]:checked`) : field?.validity.valid) continue;
      event.preventDefault();
      event.stopImmediatePropagation();
      this.showIssue(panel, message, (field?.type !== "hidden" && field) || section.querySelector("input,button"));
      return;
    }
  },

  destroyed() {
    this.el.removeEventListener("click", this.onClick, true);
    this.el.removeEventListener("keydown", this.onKeydown);
    this.el.removeEventListener("submit", this.onSubmit, true);
    this.el.removeEventListener("invalid", this.onInvalid, true);
    this.el.removeEventListener("input", this.onInput);
  }
};
