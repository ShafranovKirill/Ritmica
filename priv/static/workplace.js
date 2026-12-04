import {adminForms} from "./workplace/admin-forms.js";
import {bookingEditor} from "./workplace/booking-editor.js";
import {commentDraft} from "./workplace/comment-draft.js";
import {groupSheet, journalMoveConfirm} from "./workplace/dialog-hooks.js";
import {journalCalendar} from "./workplace/journal-calendar.js";
import {guardJournalHistory, workplace} from "./workplace/journal-workplace.js";
import {installSidebar} from "./workplace/sidebar.js";
import {installWorkTooltip} from "./workplace/tooltip.js";

const csrf = document.querySelector("meta[name='csrf-token']")?.content;

if (csrf) {
  // LiveView handles history traversal after the workplace has checked for an unsaved draft.
  window.addEventListener("popstate", guardJournalHistory, true);
  const setBrowserConnection = () => {
    document.documentElement.classList.toggle("work-browser-offline", !navigator.onLine);
  };
  window.addEventListener("online", setBrowserConnection);
  window.addEventListener("offline", setBrowserConnection);
  setBrowserConnection();

  window.addEventListener("phx:page-loading-start", ({detail}) => {
    if (["initial", "patch", "redirect"].includes(detail.kind)) {
      document.documentElement.classList.add("work-page-loading");
    }
  });
  window.addEventListener("phx:page-loading-stop", () => {
    document.documentElement.classList.remove("work-page-loading");
  });
  const socket = new window.LiveView.LiveSocket("/work-live", window.Phoenix.Socket, {
    params: {_csrf_token: csrf},
    dom: {
      onBeforeElUpdated(from, to) {
        if (from.matches("details.admin-detail[id]") && from.id === to.id) to.open = from.open;
      }
    },
    hooks: {
      JournalMoveConfirm: journalMoveConfirm,
      BookingEditor: bookingEditor,
      CommentDraft: commentDraft,
      Workplace: workplace,
      AdminForms: adminForms,
      JournalCalendar: journalCalendar,
      GroupSheet: groupSheet
    }
  });
  socket.connect();
}

installSidebar();
installWorkTooltip();
