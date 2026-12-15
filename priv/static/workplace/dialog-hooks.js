import {restoreWorkspaceMenuFocus} from "./sidebar.js";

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
      if (groupEditor && /^(personal-|group-(edit|dates)-)/.test(focused) && document.querySelector(".group-session-modal:modal")) return;
      const trigger = this.opener?.isConnected ? this.opener : document.getElementById(this.openerId || focused) ||
        (this.el.dataset.returnFocusFallback ? document.getElementById(this.el.dataset.returnFocusFallback) : null) ||
        (personalDates ? document.getElementById(focused.replace(/^personal-dates-/, "personal-edit-")) : null) ||
        (this.el.id === "window-editor" ? document.getElementById("window-open") : null) ||
        (this.el.id === "group-schedule-dialog" || this.el.id === "window-editor" ? document.getElementById("journal-actions") : null) ||
        (groupEditor ? document.getElementById("group-create") || document.getElementById("group-title") : null);
      if (trigger?.id === "group-title") trigger.tabIndex = -1;
      const menu = trigger?.closest("#work-branch-menu");
      if (menu) restoreWorkspaceMenuFocus(trigger, menu);
      else trigger?.focus();
    });
  }
};
