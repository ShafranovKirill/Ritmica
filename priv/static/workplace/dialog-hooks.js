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
    if (this.el.id === "window-editor" && document.activeElement !== document.body &&
        !this.el.contains(document.activeElement)) this.opener = document.activeElement;
    this.showModal();
    this.el.querySelector("[data-group-close]")?.focus();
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
      const trigger = this.opener?.isConnected ? this.opener : document.getElementById(focused) ||
        (this.el.id === "window-editor" ? document.getElementById("window-open") : null);
      const menu = trigger?.closest("#work-branch-menu");
      if (menu) restoreWorkspaceMenuFocus(trigger, menu);
      else trigger?.focus();
    });
  }
};
