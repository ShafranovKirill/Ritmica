import {installPhoneFields, preparePhone} from "./workplace/phone-field.js";
import {serviceEditor} from "./workplace/service-editor.js";
import {categoryOrder} from "./workplace/category-order.js";
import {publicationForms, publicationWorkbench} from "./workplace/publication.js";
import {adminForms, guardAdminHistory} from "./workplace/admin-forms.js";
import {bookingEditor} from "./workplace/booking-editor.js";
import {commentDraft} from "./workplace/comment-draft.js";
import {groupSheet, journalMoveConfirm} from "./workplace/dialog-hooks.js";
import {filterSelect, filterPeriod} from "./workplace/filter-bar.js";
import {resultToast} from "./workplace/result-toast.js";
import {journalCalendar} from "./workplace/journal-calendar.js";
import {guardJournalHistory, workplace} from "./workplace/journal-workplace.js";
import {installSidebar, workspaceSwitcher} from "./workplace/sidebar.js";
import {installWorkTooltip} from "./workplace/tooltip.js";

function syncStaffPhoto(image) {
  if (image instanceof HTMLImageElement && image.matches(".staff-avatar img")) {
    image.style.visibility = image.complete && image.naturalWidth === 0 ? "hidden" : "";
  }
}
document.addEventListener("load", event => syncStaffPhoto(event.target), true);
document.addEventListener("error", event => syncStaffPhoto(event.target), true);
document.querySelectorAll(".staff-avatar img").forEach(syncStaffPhoto);

// The SaladUI trigger and panel are siblings. Reveal invalid controls before browser focus.
document.addEventListener("invalid", event => {
  let panel = event.target.closest(".work-disclosure-content");
  while (panel) {
    const item = panel.closest(".work-disclosure-item");
    item.querySelector(":scope > details").open = true;
    panel = item.parentElement.closest(".work-disclosure-content");
  }
}, true);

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
      onNodeAdded(node) { preparePhone(node); },
      onBeforeElUpdated(from, to) {
        if (to.matches('input[type="tel"]')) queueMicrotask(() => preparePhone(from));
        if (from.matches(".work-shell") && to.matches(".work-shell")) {
          to.classList.toggle("journal-rail-compact", sessionStorage.getItem("work-rail-compact") === "true");
        }
        if (from.matches('dialog[phx-hook="GroupSheet"]:modal') && from.id === to.id) to.open = true;
        if (from.matches(".work-disclosure") && from.id === to.id &&
            from.dataset.defaultOpen === to.dataset.defaultOpen) {
          const selector = ":scope > div > .work-disclosure-item > details";
          const current = from.querySelector(selector);
          const next = to.querySelector(selector);
          if (current && next) next.open = current.open;
        }
        if (from.matches(".publication-workbench") && from.id === to.id) {
          to.toggleAttribute("data-view-preview", from.hasAttribute("data-view-preview"));
        }
      }
    },
    hooks: {
      JournalMoveConfirm: journalMoveConfirm,
      BookingEditor: bookingEditor,
      BookingStepOrder: bookingStepOrder,
      CategoryOrder: categoryOrder,
      ServiceEditor: serviceEditor,
      StaffDismissFocus: {
        destroyed() {
          requestAnimationFrame(() => document.getElementById("staff-more")?.focus({preventScroll: true}));
        }
      },
      ImageAttachment: {
        async mounted() {
          const {mountServicePhoto} = await import("./vendor/staff-description.js");
          if (this.el.isConnected) this.unmountAttachment = mountServicePhoto(this.el);
        },
        destroyed() { this.unmountAttachment?.(); }
      },
      StaffDescription: { async mounted() { const {StaffDescription} = await import("./vendor/staff-description.js"); if (this.el.isConnected) { this.staffEditorHook = StaffDescription; StaffDescription.mounted.call(this); } }, destroyed() { this.staffEditorHook?.destroyed.call(this); } },
      CommentDraft: commentDraft,
      Workplace: workplace,
      WorkspaceSwitcher: workspaceSwitcher,
      AdminForms: adminForms,
      PublicationForms: publicationForms,
      PublicationWorkbench: publicationWorkbench,
      ResultToast: resultToast,
      JournalCalendar: journalCalendar,
      GroupSheet: groupSheet,
      FilterPeriod: filterPeriod,
      FilterSelect: filterSelect
    }
  });
  socket.connect();
}

installPhoneFields();
installSidebar();
installWorkTooltip();
