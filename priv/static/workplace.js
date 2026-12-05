import {publicationForms, publicationWorkbench} from "./workplace/publication.js";
import {adminForms, guardAdminHistory} from "./workplace/admin-forms.js";
import {bookingEditor} from "./workplace/booking-editor.js";
import {commentDraft} from "./workplace/comment-draft.js";
import {groupSheet, journalMoveConfirm} from "./workplace/dialog-hooks.js";
import {journalCalendar} from "./workplace/journal-calendar.js";
import {guardJournalHistory, workplace} from "./workplace/journal-workplace.js";
import {installSidebar, workspaceSwitcher} from "./workplace/sidebar.js";
import {installWorkTooltip} from "./workplace/tooltip.js";

const analyticsFilters = {
  mounted() {
    this.period = this.el.dataset.period;
    this.collapseOnMobile();
  },
  updated() {
    if (this.period !== this.el.dataset.period && this.el.dataset.invalid === "false") {
      this.collapseOnMobile();
    }
    this.period = this.el.dataset.period;
  },
  collapseOnMobile() {
    if (!window.matchMedia("(max-width: 740px)").matches) return;
    const restoreFocus = this.el.contains(document.activeElement);
    this.el.open = false;
    if (restoreFocus) this.el.querySelector("summary").focus();
  }
};

const csrf = document.querySelector("meta[name='csrf-token']")?.content;

if (csrf) {
  // LiveView handles history traversal after the workplace has checked for an unsaved draft.
  window.addEventListener("popstate", guardJournalHistory, true);
  window.addEventListener("popstate", guardAdminHistory, true);
  const setBrowserConnection = () => {
    document.documentElement.classList.toggle("work-browser-offline", !navigator.onLine);
  };
  window.addEventListener("online", setBrowserConnection);
  window.addEventListener("offline", setBrowserConnection);
  setBrowserConnection();

  const pageLoads = new Set();
  function centerPageSpinner() {
    const region = document.querySelector(".work-loading");
    if (!region) return;
    const bounds = region.parentElement.getBoundingClientRect();
    const top = Math.max(0, bounds.top);
    const bottom = Math.min(innerHeight, bounds.bottom);
    region.style.setProperty("--loading-center", ((top + bottom) / 2 - bounds.top) + "px");
  }
  window.addEventListener("phx:page-loading-start", ({detail}) => {
    if (!["initial", "patch", "redirect"].includes(detail.kind)) return;
    pageLoads.add(detail);
    document.documentElement.classList.add("work-page-loading");
    centerPageSpinner();
    window.addEventListener("resize", centerPageSpinner);
    window.addEventListener("scroll", centerPageSpinner, true);
  });
  window.addEventListener("phx:page-loading-stop", ({detail}) => {
    if (!pageLoads.delete(detail) || pageLoads.size) return;
    document.documentElement.classList.remove("work-page-loading");
    window.removeEventListener("resize", centerPageSpinner);
    window.removeEventListener("scroll", centerPageSpinner, true);
  });
  const bookingStepOrder = {
    mounted() {
      this.el.addEventListener("dragstart", event => {
        const row = event.target.closest("[data-step][draggable=true]");
        if (row) event.dataTransfer.setData("text/x-ritmica-booking-step", row.dataset.step);
      });
      this.el.addEventListener("dragover", event => {
        if (event.target.closest("[data-step][draggable=true]") &&
            event.dataTransfer.types.includes("text/x-ritmica-booking-step")) event.preventDefault();
      });
      this.el.addEventListener("drop", event => {
        const row = event.target.closest("[data-step][draggable=true]");
        const step = event.dataTransfer.getData("text/x-ritmica-booking-step");
        if (row && step) {
          event.preventDefault();
          this.pushEvent("move-booking-step", {step, target: row.dataset.step});
        }
      });
    }
  };
  const socket = new window.LiveView.LiveSocket("/work-live", window.Phoenix.Socket, {
    params: {_csrf_token: csrf},
    dom: {
      onBeforeElUpdated(from, to) {
        if (from.matches(".work-shell") && to.matches(".work-shell")) {
          to.classList.toggle("journal-rail-compact", sessionStorage.getItem("work-rail-compact") === "true");
        }
        if (from.matches("details.admin-detail[id]") && from.id === to.id) to.open = from.open;
        if (from.matches(".publication-workbench") && from.id === to.id) {
          to.toggleAttribute("data-view-preview", from.hasAttribute("data-view-preview"));
        }
      }
    },
    hooks: {
      JournalMoveConfirm: journalMoveConfirm,
      BookingEditor: bookingEditor,
      BookingStepOrder: bookingStepOrder,
      CommentDraft: commentDraft,
      Workplace: workplace,
      WorkspaceSwitcher: workspaceSwitcher,
      AdminForms: adminForms,
      PublicationForms: publicationForms,
      PublicationWorkbench: publicationWorkbench,
      JournalCalendar: journalCalendar,
      GroupSheet: groupSheet,
      AnalyticsFilters: analyticsFilters
    }
  });
  socket.connect();
}

installSidebar();
installWorkTooltip();
