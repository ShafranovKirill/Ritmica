import {restoreWorkspaceMenuFocus} from "./sidebar.js";
import {askConfirmation} from "./confirmation.js";
import {t} from "./translations.js";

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
    this.markEditorDirty = (event) => {
      const form = event.target.form;
      if (form?.matches("[data-group-editor]") && this.el.contains(form)) {
        form.setAttribute("data-dirty", "");
      }
    };
    if (record) {
      this.el.addEventListener("input", this.markEditorDirty);
      this.el.addEventListener("change", this.markEditorDirty);
      this.handleEvent("group:editor-saved", ({id}) => {
        const form = document.getElementById(id);
        if (form && this.el.contains(form)) form.removeAttribute("data-dirty");
      });
    }
    this.guardClose = async event => {
      if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      const link = event.target.closest("[data-group-close], [data-visit-exit]") ||
        (this.el.querySelector("form[data-group-editor][data-dirty]") &&
          event.target.closest("a[href]:not([target=_blank]):not([download])"));
      if (this.approvedLink === link || !link || !this.el.querySelector("[data-dirty]")) return;
      event.preventDefault();
      event.stopPropagation();
      if (this.discardPrompt) return;
      const prompt = new AbortController();
      this.discardPrompt = prompt;
      try {
        const approved = await askConfirmation(t("Выйти без сохранения?"), {
          description: t("Несохранённые изменения будут потеряны."),
          cancel: t("Продолжить редактирование"),
          action: t("Выйти без сохранения"),
          signal: prompt.signal
        });
        if (approved && this.el.isConnected && !prompt.signal.aborted) {
          this.el.querySelectorAll("[data-draft], [data-dirty]").forEach(node => {
            node.dispatchEvent(new Event("work:discard"));
          });
          this.approvedLink = link;
          link.click();
          this.approvedLink = null;
        }
      } finally {
        this.discardPrompt = null;
      }
    };
    if (record || this.el.id === "new-booking-sheet") this.el.addEventListener("click", this.guardClose, true);
  },

  updated() {
    this.showModal();
    if (this.focusWhen !== this.el.dataset.focusWhen) {
      this.focusWhen = this.el.dataset.focusWhen;
      const field = this.el.querySelector(this.focusWhen === "edit" ? "input:not([type=hidden])" : "[data-group-close]");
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
    this.el.removeEventListener("input", this.markEditorDirty);
    this.el.removeEventListener("change", this.markEditorDirty);
    this.el.removeEventListener("click", this.guardClose, true);
    this.discardPrompt?.abort();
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
