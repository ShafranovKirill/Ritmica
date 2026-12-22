import {restoreWorkspaceMenuFocus} from "./sidebar.js";
window.addEventListener("phx:attendance:focus", ({detail: {id}}) => {
  requestAnimationFrame(() => document.getElementById(id)?.focus({preventScroll: true}));
});

export const journalMoveConfirm = {
  mounted() {
    this.el.showModal();
    this.el.addEventListener("cancel", event => {
      event.preventDefault();
      this.pushEventTo(this.el, "cancel-move", {});
    });
  },
  destroyed() {
    const source = this.el.dataset.booking;
    requestAnimationFrame(() => {
      const row = document.querySelector(".journal-save-result")?.dataset.visitId || source;
      document.getElementById(`journal-event-${row}`)?.focus({preventScroll: true});
    });
  }
};

export const groupSheet = {
  mounted() {
    const record = this.el.matches(".schedule-record-drawer, .schedule-session-editor");
    if (record && document.activeElement?.id && !this.el.contains(document.activeElement)) {
      this.openerId =
        document.activeElement.closest("[data-activity-details]")?.id.replace(/-details$/, "-trigger") ||
        document.activeElement.id;
    }
    this.focusWhen = this.el.dataset.focusWhen;
    if (this.el.id === "group-schedule-dialog" && this.el.dataset.returnFocus === "journal-group-slot") {
      const slot = document.querySelector("[data-group-schedule-opener]");
      this.openerId = slot?.id;
      slot?.removeAttribute("data-group-schedule-opener");
    }
    if (this.el.id === "window-editor" && document.activeElement !== document.body &&
        !this.el.contains(document.activeElement)) this.opener = document.activeElement;
    this.showModal();
    const target = document.getElementById(this.el.dataset.initialFocus);
    if (target && this.el.contains(target)) target.focus();
    else this.el.querySelector("[data-group-close]")?.focus();
    this.cancel = (event) => {
      event.preventDefault();
      this.el.querySelector("[data-group-close]")?.click();
    };
    this.el.addEventListener("cancel", this.cancel);
  },

  updated() {
    this.showModal();
    if (this.focusWhen !== this.el.dataset.focusWhen) {
      this.focusWhen = this.el.dataset.focusWhen;
      const field = this.focusWhen === "edit"
        ? this.el.querySelector("input:not([type=hidden])")
        : this.el.querySelector("#schedule-edit-date") || this.el.querySelector("[data-group-close]");
      field?.focus({preventScroll: true});
    }
  },

  showModal() {
    if (this.el.matches(":modal")) return;
    if (this.el.open) this.el.close();
    this.el.showModal();
  },

  destroyed() {
    this.el.removeEventListener("cancel", this.cancel);
    if (this.el.open) this.el.close();
    const focused = this.el.dataset.returnFocus;
    if (focused) requestAnimationFrame(() => {
      const personalDates = this.el.id === "personal-dates-dialog";
      const groupEditor = this.el.id === "group-schedule-dialog" || this.el.id === "group-delete-dialog" || personalDates;
      if (groupEditor && /^(personal-|group-(edit|dates)-)/.test(focused) && document.querySelector(".group-session-modal:modal, .schedule-record-drawer:modal")) return;
      const trigger = this.opener?.isConnected ? this.opener : document.getElementById(this.openerId || focused) ||
        (this.el.dataset.returnFocusFallback ? document.getElementById(this.el.dataset.returnFocusFallback) : null) ||
        (personalDates ? document.getElementById(focused.replace(/^personal-dates-/, "personal-edit-")) : null) ||
        (this.el.id === "window-editor" ? document.getElementById("window-open") : null) ||
        (this.el.id === "group-schedule-dialog" || this.el.id === "window-editor" ? document.getElementById("journal-heading") : null) ||
        (groupEditor ? document.getElementById("group-create") || document.getElementById("group-title") : null);
      if (trigger?.id === "group-title") trigger.tabIndex = -1;
      const menu = trigger?.closest("#work-branch-menu");
      const record = document.querySelector(".schedule-record-drawer:modal, .schedule-session-editor:modal, .schedule-editor-modal:modal");
      if (menu && !record) restoreWorkspaceMenuFocus(trigger, menu);
      else if (!record || record.contains(trigger)) trigger?.focus({preventScroll: true});
    });
  }
};

// Keep a draft safe when another note on the same page has actions.
export const entityNotes = {
  mounted() {
    this.syncDraft = ({detail:{dirty}}) => {
      this.el.querySelectorAll("article button").forEach(button => {
        button.disabled = dirty;
      });
    };
    this.el.addEventListener("editor:change", this.syncDraft);
  },
  destroyed() {
    this.el.removeEventListener("editor:change", this.syncDraft);
  }
};
