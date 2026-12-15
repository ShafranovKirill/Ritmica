// Retain an unacknowledged submit across LiveView reconnects in this tab.
let pendingEntry;

export const bookingEditor = {
  mounted() {
    this.scope = JSON.stringify([this.el.dataset.actor, location.pathname, location.search]);
    this.preference = `ritmica:booking-pins:${this.el.dataset.org}:${this.el.dataset.actor}`;
    if (pendingEntry?.scope !== this.scope) pendingEntry = null;
    try {
      const fields = JSON.parse(localStorage.getItem(this.preference) || "[]");
      if (fields.length) this.pushEventTo(this.el, "pins", {fields});
    } catch { /* Storage is optional. */ }
    this.handleEvent("appointment:pins", ({fields}) => {
      try { localStorage.setItem(this.preference, JSON.stringify(fields)); } catch {}
    });
    this.handleEvent("appointment:panel", ({panel}) => {
      const column = this.el.querySelector(".appointment-middle");
      const target = panel === "services" ? column?.querySelector("[aria-pressed=true]") : column?.querySelector("header button");
      target?.focus({preventScroll: true});
      if (matchMedia("(max-width:760px)").matches) column?.scrollIntoView({block: "start"});
    });
    this.handleEvent("journal:entry-result", ({key, saved, field}) => {
      if (key !== this.el.querySelector("input[name=key]")?.value) return;
      if (pendingEntry?.payload.key === key) pendingEntry = null;
      if (saved) {
        this.setDirty(false);
      } else {
        requestAnimationFrame(() => {
          if (field) {
            this.el.querySelector(`[name="entry[${field}]"]`)?.focus();
          } else {
            this.el.querySelector(".appointment-footer [role=alert]")?.focus();
          }
        });
      }
    });
    this.formChange = event => {
      const field = event.target.name;
      if (field?.startsWith("entry[") && field !== "entry[service_query]") this.setDirty(true);
    };
    this.formAction = event => {
      if (event.target.closest("[phx-click=status], [phx-click=pick], [phx-click=customer-create], [phx-click=customer-search-again], [phx-click=series-weekday]")) {
        this.setDirty(true);
      }
    };
    this.discard = () => {
      if (pendingEntry?.scope === this.scope) pendingEntry = null;
      this.setDirty(false);
    };
    this.unload = event => {
      if (!this.dirty) return;
      event.preventDefault();
      event.returnValue = "";
    };
    this.el.addEventListener("input", this.formChange);
    this.el.addEventListener("change", this.formChange);
    this.el.addEventListener("click", this.formAction);
    this.el.addEventListener("work:discard", this.discard);
    window.addEventListener("beforeunload", this.unload);
    this.searchInput = event => {
      const field = event.target;
      if (!field.matches("#appointment-customer-query")) return;
      this.query = field;
      this.syncSearch();
    };
    this.el.addEventListener("input", this.searchInput);
    this.handleEvent("appointment:searched", ({field, value}) => {
      if (this.query?.name === `entry[${field}]` && this.query.value === value) {
        this.query = null;
        this.syncSearch();
      }
    });
    this.submit = event => {
      const fields = new FormData(event.target);
      const entry = {};
      for (const [name, value] of fields) {
        const match = /^entry\[(\w+)\](\[\])?$/.exec(name);
        if (!match) continue;
        if (match[2]) (entry[match[1]] ??= []).push(value);
        else entry[match[1]] = value;
      }
      this.retried = false;
      pendingEntry = {scope:this.scope, payload:{key:fields.get("key"), operation:fields.get("operation"), revision:fields.get("revision"), entry}};
    };
    this.el.addEventListener("submit", this.submit, true);
    this.retryPending();
  },
  syncSearch() {
    this.el.toggleAttribute("data-pending-search", Boolean(this.query));
    this.el.toggleAttribute("data-searching", (this.query?.value.trim().length ?? 0) >= 2);
  },
  setDirty(dirty) {
    this.dirty = dirty;
    this.el.toggleAttribute("data-dirty", dirty);
  },
  updated() {
    this.syncSearch();
    this.setDirty(Boolean(this.dirty));
  },
  disconnected() { this.retried = false; },
  reconnected() { this.retryPending(); },
  retryPending() {
    if (!this.retried && pendingEntry?.scope === this.scope) {
      this.retried = true;
      this.pushEventTo(this.el, "save", pendingEntry.payload);
    }
  },
  destroyed() {
    this.el.removeEventListener("input", this.formChange);
    this.el.removeEventListener("change", this.formChange);
    this.el.removeEventListener("click", this.formAction);
    this.el.removeEventListener("work:discard", this.discard);
    window.removeEventListener("beforeunload", this.unload);
    this.el.removeEventListener("input", this.searchInput);
    this.el.removeEventListener("submit", this.submit, true);
  }
};
