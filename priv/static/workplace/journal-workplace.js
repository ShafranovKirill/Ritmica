import {t} from "./translations.js";
import {clearDrafts, writeDraft} from "./comment-draft.js";
import {syncJournalRail} from "./sidebar.js";

export const workplace = {
  mounted() {
    this.click = (event) => {
      if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      if (event.target === this.panel) {
        this.panel.querySelector("[data-close-visit]").click();
        return;
      }
      const target = event.target.closest("a, button");
      if (!target) return;
      if (target.matches("[data-copy-calendar]")) {
        const field = this.el.querySelector("#calendar-feed-url");
        field.select();
        navigator.clipboard?.writeText(field.value).then(() => {
          target.textContent = t("Ссылка скопирована");
        }).catch(() => field.focus());
        return;
      }

      if (target.matches("[id^='open-visit-'], [data-new-booking]")) {
        this.opener = target.id || "journal-new-booking";
      } else if (target.matches("[data-save-comment][aria-disabled='true']")) {
        event.preventDefault();
        event.stopPropagation();
      }
    };

    this.cancel = (event) => {
      if (event.target.matches("#visit-sheet, #new-booking-sheet")) {
        event.preventDefault();
        event.target.querySelector("[data-close-visit]").click();
      }
    };

    this.search = (event) => {
      if (event.target.closest("[data-journal-time=true]") && event.target.value) {
        const input = event.target.form.elements["entry[time]"];
        input.value = event.target.value;
        input.dispatchEvent(new Event("input", {bubbles: true}));
        return;
      }
    };

    this.submit = (event) => {
      if (!event.target.matches("[data-work-signout]")) return;
      clearDrafts();
    };

    this.rememberCalendarOpener = (event) => { this.opener = event.detail; };
    this.el.addEventListener("journal:open", this.rememberCalendarOpener);
    this.el.addEventListener("click", this.click);
    this.el.addEventListener("cancel", this.cancel, true);
    this.el.addEventListener("input", this.search);
    this.el.addEventListener("submit", this.submit);
    syncJournalRail(this.el.querySelector(".work-shell"));
    this.syncPanel();
  },

  updated() {
    syncJournalRail(this.el.querySelector(".work-shell"));
    this.syncPanel();
  },

  disconnected() {
    this.el.setAttribute("data-work-offline", "");
  },

  reconnected() {
    this.el.removeAttribute("data-work-offline");
  },

  destroyed() {
    this.el.removeEventListener("journal:open", this.rememberCalendarOpener);
    this.el.removeEventListener("click", this.click);
    this.el.removeEventListener("cancel", this.cancel, true);
    this.el.removeEventListener("input", this.search);
    this.el.removeEventListener("submit", this.submit);
  },

  syncPanel() {
    const next = this.el.querySelector("#visit-sheet, #new-booking-sheet");
    const previousId = this.visitId;
    this.panel = next;
    this.visitId = next?.dataset.visitId ?? next?.id;
    if (next) {
      const draftKey = next.querySelector("[data-draft]")?.dataset.draft;
      if (this.draftKey && this.draftKey !== draftKey) writeDraft(this.draftKey, null);
      this.draftKey = draftKey;
      if (!next.open) {
        next.showModal();
        next.querySelector("[data-close-visit]").focus({preventScroll: true});
      }
    } else if (previousId) {
      if (this.draftKey) writeDraft(this.draftKey, null);
      this.draftKey = null;
      const opener = this.opener || `open-visit-${previousId}`;
      this.opener = null;
      // The calendar may replace its events when the visit closes.
      requestAnimationFrame(() => {
        if (this.panel || !this.el.isConnected) return;
        const trigger = document.getElementById(opener) ??
          (opener.startsWith("journal-slot-") ? document.getElementById("journal-new-booking") : null);
        const collapsedMenu = trigger?.closest("details:not([open])");
        const visibleTrigger = collapsedMenu?.querySelector(":scope > summary") ?? trigger;
        const fallback = document.getElementById("journal-heading") ?? this.el.querySelector(".work-alert a");
        (visibleTrigger ?? fallback)?.focus({preventScroll: true});
      });
    }
  }
};
