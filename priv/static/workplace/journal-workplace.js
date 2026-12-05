import {t} from "./translations.js";
import {clearDrafts, writeDraft} from "./comment-draft.js";
import {syncJournalRail} from "./sidebar.js";

let guardPopState;

export function guardJournalHistory(event) {
  guardPopState?.(event);
}

export const workplace = {
  mounted() {
    this.rememberLocation = () => {
      this.location = window.location.href;
      this.position = history.state?.position ?? 0;
      this.navigationIndex = window.navigation?.currentEntry?.index;
    };
    this.rememberLocation();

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
      } else if (target.matches("[data-close-visit], [data-visit-exit]")) {
        this.guardExit(event, () => {
          if (target.matches("[data-close-visit]") && this.canGoBack()) {
            history.back();
          } else {
            this.approvedLink = target;
            target.click();
            this.approvedLink = null;
          }
        }, target);
      } else if (target.matches("[data-save-comment][aria-disabled='true']")) {
        event.preventDefault();
        event.stopPropagation();
      }
    };

    this.cancel = (event) => {
      if (event.target.matches("#visit-sheet, #new-booking-sheet")) {
        event.preventDefault();
        event.target.querySelector("[data-close-visit]").click();
      } else if (event.target.id === "work-discard") {
        this.discardNavigation = null;
      }
    };

    this.pop = (event) => {
      if (this.restoreHistory) {
        event.stopImmediatePropagation();
        const restored = this.restoreHistory;
        this.restoreHistory = null;
        this.askToDiscard(restored);
        return;
      }
      if (!this.panel?.querySelector("[data-dirty]")) return;
      const destination = new URL(window.location.href);
      if (destination.pathname === new URL(this.location).pathname) return;

      const nextIndex = window.navigation?.currentEntry?.index;
      const delta = Number.isInteger(nextIndex) && Number.isInteger(this.navigationIndex)
        ? nextIndex - this.navigationIndex
        : Math.sign((event.state?.position ?? 0) - this.position);
      if (!delta) return;
      event.stopImmediatePropagation();
      this.restoreHistory = () => history.go(delta);
      history.go(-delta);
    };

    this.search = (event) => {
      if (event.target.matches("[data-journal-time]") && event.target.value) {
        const input = event.target.form.elements["entry[time]"];
        input.value = event.target.value;
        input.dispatchEvent(new Event("input", {bubbles: true}));
        return;
      }
      if (!event.target.matches("[data-filter-organizations]")) return;
      const query = event.target.value.trim().toLocaleLowerCase("ru");
      let visible = 0;
      for (const row of this.el.querySelectorAll("[data-organization-name]")) {
        row.hidden = !row.dataset.organizationName.toLocaleLowerCase("ru").includes(query);
        if (!row.hidden) visible++;
      }
      this.el.querySelector("[data-no-organizations]").hidden = visible > 0;
    };

    this.submit = (event) => {
      const confirmation = event.target.closest("#work-discard");
      if (confirmation) {
        event.preventDefault();
        const navigate = this.discardNavigation;
        this.discardNavigation = null;
        confirmation.close();
        if (event.submitter?.value === "discard" && navigate) {
          this.panel?.querySelector("[data-draft]")?.dispatchEvent(new Event("work:discard"));
          navigate();
        }
        return;
      }

      if (!event.target.matches("[data-work-signout]")) return;
      try {
        for (const key of Object.keys(sessionStorage)) {
          if (key.startsWith("ritmica/work/")) sessionStorage.removeItem(key);
        }
      } catch {
        // Some browsers block sessionStorage.
      }
      clearDrafts();
    };

    this.rememberCalendarOpener = (event) => { this.opener = event.detail; };
    this.el.addEventListener("journal:open", this.rememberCalendarOpener);
    this.el.addEventListener("click", this.click);
    this.el.addEventListener("cancel", this.cancel, true);
    this.el.addEventListener("input", this.search);
    this.el.addEventListener("submit", this.submit);
    guardPopState = this.pop;
    window.addEventListener("phx:navigate", this.rememberLocation);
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
    if (guardPopState === this.pop) guardPopState = null;
    window.removeEventListener("phx:navigate", this.rememberLocation);
    document.body.classList.remove("work-modal-open");
  },

  canGoBack() {
    return Boolean(this.opener);
  },

  guardExit(event, navigate, target) {
    if (this.approvedLink === target) return;
    if (this.panel?.querySelector("[data-dirty]")) {
      event.preventDefault();
      event.stopPropagation();
      this.askToDiscard(navigate);
    } else if (target.matches("[data-close-visit]") && this.canGoBack()) {
      event.preventDefault();
      event.stopPropagation();
      history.back();
    }
  },

  askToDiscard(navigate) {
    const confirmation = this.el.querySelector("#work-discard");
    if (confirmation.open) return;
    this.discardNavigation = navigate;
    confirmation.showModal();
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
      this.discardNavigation = null;
      this.el.querySelector("#work-discard").close();
      const opener = this.opener || `open-visit-${previousId}`;
      this.opener = null;
      // The calendar may replace its events when the visit closes.
      requestAnimationFrame(() => {
        if (this.panel || !this.el.isConnected) return;
        const trigger = document.getElementById(opener);
        const collapsedMenu = trigger?.closest("details:not([open])");
        const visibleTrigger = collapsedMenu?.querySelector(":scope > summary") ?? trigger;
        const fallback = document.getElementById("journal-heading") ?? this.el.querySelector(".work-alert a");
        (visibleTrigger ?? fallback)?.focus({preventScroll: true});
      });
    }
    document.body.classList.toggle("work-modal-open", Boolean(next));
  }
};
