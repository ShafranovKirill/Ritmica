const csrf = document.querySelector("meta[name='csrf-token']")?.content;
const drafts = new Map();
let guardPopState;

function readDraft(key) {
  try {
    return drafts.get(key) ?? JSON.parse(sessionStorage.getItem(key));
  } catch {
    return drafts.get(key);
  }
}

function writeDraft(key, record) {
  if (record) drafts.set(key, record);
  else drafts.delete(key);

  try {
    if (record) sessionStorage.setItem(key, JSON.stringify(record));
    else sessionStorage.removeItem(key);
  } catch {
    // A blocked storage API still allows recovery while this page is open.
  }
}

const commentDraft = {
  mounted() {
    this.storageKey = this.el.dataset.draft;
    this.record = readDraft(this.storageKey);
    this.offline = false;
    this.submitting = false;
    this.captureDraft = () => {
      const {comment, revision, key} = this.el.elements;
      const saved = this.record?.saved ?? this.el.dataset.savedComment;
      this.setRecord(comment.value === saved ? null : {
        comment: comment.value, revision: revision.value, key: key.value, saved, pending: false
      });
      this.sync();
    };
    this.submitDraft = (event) => {
      if (this.offline || !navigator.onLine || this.record?.pending || this.conflicted()) {
        event.preventDefault();
        event.stopImmediatePropagation();
        return;
      }
      const {comment, revision, key} = this.el.elements;
      this.setRecord({
        comment: comment.value, revision: revision.value, key: key.value,
        saved: this.record?.saved ?? this.el.dataset.savedComment, pending: true
      });
      this.submitting = true;
      // LiveView serializes the form in its submit listener.
      queueMicrotask(() => this.sync());
    };
    this.rebase = (event) => {
      if (event.target.closest("[data-rebase-comment]") && !this.record?.pending) {
        this.pushEvent("apply-to-current", {
          comment: this.el.elements.comment.value, revision: this.el.dataset.currentRevision
        });
      }
    };
    this.discard = () => {
      this.submitting = false;
      this.setRecord(null);
      this.el.elements.comment.value = this.el.dataset.savedComment;
      this.sync();
    };
    this.el.addEventListener("work:discard", this.discard);
    this.networkChanged = () => this.sync();
    window.addEventListener("online", this.networkChanged);
    window.addEventListener("offline", this.networkChanged);
    this.el.addEventListener("input", this.captureDraft);
    this.el.addEventListener("submit", this.submitDraft, true);
    this.el.addEventListener("click", this.rebase);

    this.handleEvent("visit:saved", ({key, next_key, revision, comment}) => {
      if (this.record?.key !== key) return;
      this.submitting = false;
      this.setRecord(null);
      this.el.elements.key.value = next_key;
      this.el.elements.revision.value = revision;
      this.el.elements.comment.value = comment ?? "";
      this.sync();
    });
    this.handleEvent("visit:rejected", ({key}) => {
      if (this.record?.key !== key) return;
      this.submitting = false;
      this.setRecord({...this.record, pending: false});
      this.sync();
    });
    this.handleEvent("visit:rebase", ({key, revision, saved}) => {
      const comment = this.el.elements.comment.value;
      this.setRecord(comment === saved ? null : {key, revision, comment, saved, pending: false});
      this.sync();
    });
    this.sync();
    this.recoverSubmission();
  },

  updated() {
    this.sync();
  },

  disconnected() {
    this.offline = true;
    this.submitting = false;
    this.sync();
  },

  reconnected() {
    this.offline = false;
    this.sync();
    this.recoverSubmission();
  },

  destroyed() {
    this.el.removeEventListener("work:discard", this.discard);
    window.removeEventListener("online", this.networkChanged);
    window.removeEventListener("offline", this.networkChanged);
    this.el.removeEventListener("input", this.captureDraft);
    this.el.removeEventListener("submit", this.submitDraft, true);
    this.el.removeEventListener("click", this.rebase);
  },

  setRecord(value) {
    this.record = value;
    writeDraft(this.storageKey, value);
    this.el.toggleAttribute("data-dirty", Boolean(value));
  },

  conflicted() {
    const revision = this.record?.revision ?? this.el.dataset.serverRevision;
    return String(revision) !== this.el.dataset.currentRevision;
  },

  sync() {
    const {comment, revision, key} = this.el.elements;
    if (this.record) {
      if (comment.value !== this.record.comment) comment.value = this.record.comment;
      revision.value = this.record.revision;
      key.value = this.record.key;
    }
    this.el.toggleAttribute("data-dirty", Boolean(this.record));
    comment.readOnly = Boolean(this.record?.pending);
    this.el.querySelector("[data-comment-conflict]").hidden = !this.conflicted() || Boolean(this.record?.pending);
    this.el.querySelector("[data-pending-save]").hidden = !this.record?.pending;
    const submit = this.el.closest("dialog").querySelector("[data-save-comment]");
    if (submit) {
      const unavailable = this.offline || !navigator.onLine || this.record?.pending || this.conflicted();
      submit.setAttribute("aria-disabled", String(Boolean(unavailable)));
      submit.toggleAttribute("data-comment-saving", Boolean(this.record?.pending));
    }
  },

  recoverSubmission() {
    if (!this.record?.pending || this.submitting) return;
    this.submitting = true;
    const {comment, revision, key} = this.record;
    this.pushEvent("save-comment", {comment, revision: String(revision), key});
  }
};

const workplace = {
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
          target.textContent = "Ссылка скопирована";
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
      drafts.clear();
    };

    this.rememberCalendarOpener = (event) => { this.opener = event.detail; };
    this.el.addEventListener("journal:open", this.rememberCalendarOpener);
    this.el.addEventListener("click", this.click);
    this.el.addEventListener("cancel", this.cancel, true);
    this.el.addEventListener("input", this.search);
    this.el.addEventListener("submit", this.submit);
    guardPopState = this.pop;
    window.addEventListener("phx:navigate", this.rememberLocation);
    this.syncPanel();
  },

  updated() {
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
      const trigger = document.getElementById(this.opener || `open-visit-${previousId}`);
      const fallback = document.getElementById("journal-heading") ?? this.el.querySelector(".work-alert a");
      (trigger ?? fallback)?.focus({preventScroll: true});
      this.opener = null;
    }
    document.body.classList.toggle("work-modal-open", Boolean(next));
  }
};

const journalColors = {
  waiting: "#175e86", acknowledged: "#1749a1", arrived: "#1e684d", completed: "#355646",
  cancelled: "#525968", no_show: "#9a3f43", payment_hold: "#835115", confirmed: "#175e86"
};
const resourceColors = ["#175e86", "#61428f", "#1e684d", "#8a4d27", "#8c3b64", "#405780"];

const journalCalendar = {
  mounted() {
    this.updateCalendar();
  },

  updated() {
    this.updateCalendar();
  },

  destroyed() {
    if (this.calendar) window.EventCalendar.destroy(this.calendar);
  },

  remember(id) {
    this.el.dispatchEvent(new CustomEvent("journal:open", {bubbles: true, detail: id}));
  },

  openEvent(id) {
    this.remember(`journal-event-${id}`);
    this.pushEvent("calendar-open", {id});
  },

  updateCalendar() {
    if (!window.EventCalendar) return;
    const signature = this.el.dataset.calendar;
    const color = this.el.dataset.color;
    if (signature === this.signature && color === this.color) {
      this.el.setAttribute("data-ready", "");
      return;
    }

    const data = JSON.parse(signature);
    const date = `${data.day}T00:00:00Z`;
    const view = {day: "resourceTimeGridDay", week: "resourceTimeGridWeek", list: "listDay"}[data.view];
    const step = Math.min(data.step, 60);
    const events = data.events.map(event => {
      const props = event.extendedProps;
      const backgroundColor = color === "status" ? journalColors[props.status] :
        resourceColors[Number(props[color + "_id"]) % resourceColors.length];
      return {...event, backgroundColor};
    });
    const selectedDates = {date, firstDay: new Date(date).getUTCDay()};
    const columnWidth = data.view === "week" ? "124px" : data.resources.length > 4 ? "188px" : undefined;

    if (!this.calendar || this.data.branch !== data.branch || this.data.view !== data.view) {
      if (this.calendar) window.EventCalendar.destroy(this.calendar);
      this.calendar = window.EventCalendar.create(this.el, {
        ...selectedDates,
        view,
        timeZone: "UTC",
        locale: "ru-RU",
        headerToolbar: false,
        allDaySlot: false,
        height: view === "listDay" ? "auto" : "min(63vh, 47rem)",
        columnWidth,
        slotDuration: {minutes: step},
        slotLabelInterval: "01:00",
        scrollTime: "08:00",
        editable: true,
        eventDurationEditable: false,
        eventStartEditable: true,
        resources: data.resources,
        events: [...data.windows, ...events],
        dateClick: info => {
          if (!info.resource) return;
          const starts = info.dateStr;
          const staff = String(info.resource.id);
          if (!this.data.windows.some(window => window.resourceId === staff &&
              starts >= window.start.slice(0, 19) && starts < window.end.slice(0, 19))) return;
          this.remember("journal-new-booking");
          this.pushEvent("calendar-new", {starts, staff_id: staff});
        },
        displayEventTime: data.view !== "list",
        eventContent: ({event}) => {
          const props = event.extendedProps;
          const content = document.createElement("span");
          content.className = data.view === "list" ? "journal-list-entry" : "journal-grid-entry";
          const parts = data.view === "list"
            ? [["time", props.start.slice(11, 16)], ["title", props.customer],
               ["service", props.service], ["performer", props.performer], ["status", props.label]]
            : [["title", event.title], ["status", props.label]];
          for (const [kind, text] of parts) {
            const part = document.createElement("span");
            part.className = `journal-event-${kind}`;
            part.textContent = text;
            content.append(part);
          }
          return {domNodes: [content]};
        },
        eventDidMount: ({el, event}) => {
          if (event.display === "background") return;
          el.id = `journal-event-${event.id}`;
          el.tabIndex = 0;
          el.setAttribute("role", "button");
          const time = event.extendedProps.start.slice(11, 16);
          el.setAttribute("aria-label", `${time} · ${event.title} · ${event.extendedProps.performer} · ${event.extendedProps.label}`);
          el.addEventListener("keydown", key => {
            if (!["Enter", " "].includes(key.key)) return;
            key.preventDefault();
            this.openEvent(event.id);
          });
        },
        eventClick: ({event}) => { if (event.display !== "background") this.openEvent(event.id); },
        eventDrop: ({event, delta, oldResource, newResource, revert}) => {
          const initial = event.extendedProps.start;
          const seconds = delta.days * 86400 + delta.seconds;
          const starts = new Date(Date.parse(initial) + seconds * 1000).toISOString();
          const staff = newResource?.id ?? event.resourceIds[0];
          revert();
          if (!seconds && oldResource?.id === newResource?.id) return;
          this.remember(`journal-event-${event.id}`);
          this.pushEvent("calendar-move", {id: event.id, starts, staff_id: staff});
        }
      });
    } else {
      for (const [option, value] of Object.entries(selectedDates)) {
        if (this.data.day !== data.day) this.calendar.setOption(option, value);
      }
      if (JSON.stringify(this.data.resources) !== JSON.stringify(data.resources)) {
        this.calendar.setOption("resources", data.resources);
        this.calendar.setOption("columnWidth", columnWidth);
      }
      this.calendar.setOption("events", [...data.windows, ...events]);
    }
    this.data = data;
    this.signature = signature;
    this.color = color;
    this.el.classList.add("journal-calendar-ready");
    this.el.setAttribute("data-ready", "");
  }
};

const adminForms = {
  mounted() {
    this.dirty = new Set();
    this.isEditor = (form) => form?.matches('[data-admin-editor]');
    this.onInput = (event) => {
      const form = event.target.form;
      if (this.isEditor(form)) this.dirty.add(form.id);
    };
    this.onCopy = async (event) => {
      const button = event.target.closest("[data-copy-field]");
      if (!button) return;

      const field = document.getElementById(button.dataset.copyField);
      const feedback = this.el.querySelector("[data-copy-feedback]");
      if (!field || !feedback) return;
      try {
        await navigator.clipboard.writeText(field.value);
        feedback.textContent = "Скопировано.";
      } catch {
        field.focus();
        field.select();
        feedback.textContent = "Скопируйте выделенное значение.";
      }
    };
    this.el.addEventListener("click", this.onCopy);
    this.onNavigate = (event) => {
      const link = event.target.closest('a[data-phx-link]');
      if (!link || !this.hasChanges()) return;
      if (window.confirm("Перейти без сохранения изменений?")) {
        this.dirty.clear();
      } else {
        event.preventDefault();
        event.stopPropagation();
      }
    };
    this.filterValues = new WeakMap();
    this.rememberFilter = (event) => {
      const input = event.target;
      if (input.form?.matches("[data-admin-filter]")) this.filterValues.set(input, input.value);
    };
    this.confirmFilter = (event) => {
      const input = event.target;
      if (!input.form?.matches("[data-admin-filter]") || !this.hasChanges()) return;
      if (window.confirm("Сменить выборку без сохранения изменений?")) {
        this.dirty.clear();
        this.filterValues.set(input, input.value);
      } else {
        input.value = this.filterValues.get(input) ?? input.defaultValue;
        event.stopPropagation();
      }
    };
    this.onUnload = (event) => {
      if (!this.hasChanges()) return;
      event.preventDefault();
      event.returnValue = "";
    };
    this.el.addEventListener("focusin", this.rememberFilter);
    this.el.addEventListener("input", this.confirmFilter, true);
    this.el.addEventListener("change", this.confirmFilter, true);
    this.el.addEventListener("input", this.onInput);
    this.el.addEventListener("change", this.onInput);
    this.el.addEventListener("click", this.onNavigate, true);
    window.addEventListener("beforeunload", this.onUnload);
    this.handleEvent("admin:saved", ({ id, reset }) => {
      this.dirty.delete(id);
      if (reset) document.getElementById(id)?.reset();
    });
    this.handleEvent("admin:invalid", ({ id }) => {
      requestAnimationFrame(() => document.getElementById(id)?.querySelector('[aria-invalid="true"]')?.focus());
    });
  },

  hasChanges() {
    return [...this.dirty].some((id) => document.getElementById(id));
  },

  destroyed() {
    this.el.removeEventListener("focusin", this.rememberFilter);
    this.el.removeEventListener("input", this.confirmFilter, true);
    this.el.removeEventListener("change", this.confirmFilter, true);
    this.el.removeEventListener("input", this.onInput);
    this.el.removeEventListener("change", this.onInput);
    this.el.removeEventListener("click", this.onNavigate, true);
    this.el.removeEventListener("click", this.onCopy);
    window.removeEventListener("beforeunload", this.onUnload);
  }
};

const groupSheet = {
  mounted() {
    this.el.removeAttribute("open");
    this.el.showModal();
    this.el.querySelector("[data-group-close]")?.focus();
    this.cancel = (event) => {
      event.preventDefault();
      this.el.querySelector("[data-group-close]")?.click();
    };
    this.el.addEventListener("cancel", this.cancel);
  },

  destroyed() {
    this.el.removeEventListener("cancel", this.cancel);
    const focused = this.el.dataset.returnFocus;
    if (focused) requestAnimationFrame(() => document.getElementById(focused)?.focus());
  }
};

if (csrf) {
  // LiveView handles history traversal after the workplace has checked for an unsaved draft.
  window.addEventListener("popstate", (event) => guardPopState?.(event), true);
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
    hooks: {CommentDraft: commentDraft, Workplace: workplace, AdminForms: adminForms, JournalCalendar: journalCalendar, GroupSheet: groupSheet}
  });
  socket.connect();
}

class SidebarCalendar extends HTMLElement {
  static observedAttributes = ["data-day", "data-journal"];

  connectedCallback() {
    if (!this.shadowRoot) {
      this.attachShadow({mode: "open"}).innerHTML = `
        <style>
          :host {display:block; font-size:.78rem; font-variant-numeric:tabular-nums}
          header {display:flex; align-items:center; justify-content:space-between; margin-bottom:.35rem}
          strong {font-weight:620; text-transform:capitalize}
          button, a {font:inherit; color:inherit; border:0; border-radius:.4rem; cursor:pointer}
          button {background:transparent; width:1.75rem; height:1.75rem; display:grid; place-items:center}
          svg {width:14px; height:14px; stroke:currentColor; fill:none; stroke-width:1.7}
          .grid {display:grid; grid-template-columns:repeat(7,minmax(0,1fr)); gap:2px; text-align:center}
          span {font-size:.67rem; color:var(--muted); line-height:1.75}
          a {display:grid; place-items:center; height:1.55rem; text-decoration:none; line-height:1}
          button:hover, a:hover {background:var(--hover)}
          a[aria-current] {background:var(--primary); color:var(--on-primary); font-weight:700}
          :focus-visible {outline:2px solid var(--focus); outline-offset:-2px}
        </style>
        <header><button type="button" aria-label="Предыдущий месяц"><svg viewBox="0 0 16 16" aria-hidden="true"><path d="m10 3-5 5 5 5"/></svg></button>
        <strong aria-live="polite"></strong><button type="button" aria-label="Следующий месяц"><svg viewBox="0 0 16 16" aria-hidden="true"><path d="m6 3 5 5-5 5"/></svg></button></header>
        <div class="grid weekdays"></div><div class="grid days"></div>`;
      this.shadowRoot.querySelector(".weekdays").innerHTML =
        ["пн","вт","ср","чт","пт","сб","вс"].map(day => `<span>${day}</span>`).join("");
      this.shadowRoot.querySelectorAll("button").forEach((button, index) => {
        button.onclick = () => {
          this.month.setUTCMonth(this.month.getUTCMonth() + (index ? 1 : -1));
          this.renderMonth();
        };
      });
    }
    this.resetMonth();
  }

  attributeChangedCallback() {
    if (this.shadowRoot) this.resetMonth();
  }

  resetMonth() {
    const day = new Date(this.dataset.day + "T12:00:00Z");
    this.selected = Number.isFinite(day.getTime()) ? day : new Date();
    this.month = new Date(Date.UTC(this.selected.getUTCFullYear(), this.selected.getUTCMonth(), 1));
    this.renderMonth();
  }

  renderMonth() {
    const formatter = new Intl.DateTimeFormat("ru", {month:"long", year:"numeric", timeZone:"UTC"});
    this.shadowRoot.querySelector("strong").textContent = formatter.format(this.month).replace(/ г\.$/, "");
    const days = this.shadowRoot.querySelector(".days");
    days.replaceChildren();
    const date = new Date(this.month);
    while (date.getUTCMonth() === this.month.getUTCMonth()) {
      const iso = date.toISOString().slice(0,10);
      const link = document.createElement("a");
      const url = new URL(this.dataset.journal, location.origin);
      url.searchParams.set("day", iso);
      link.href = url.href;
      link.textContent = date.getUTCDate();
      link.setAttribute("aria-label", date.toLocaleDateString("ru", {dateStyle:"full", timeZone:"UTC"}));
      if (iso === this.selected.toISOString().slice(0,10)) link.setAttribute("aria-current", "date");
      if (date.getUTCDate() === 1) link.style.gridColumnStart = (date.getUTCDay()+6)%7+1;
      days.append(link);
      date.setUTCDate(date.getUTCDate()+1);
    }
  }
}
customElements.define("ritmica-calendar", SidebarCalendar);

function toggleRail(shell, expanded) {
  shell.classList.toggle("sidebar-expanded", expanded);
  shell.querySelector("[data-sidebar-toggle]")?.setAttribute("aria-expanded", String(expanded));
}
document.addEventListener("click", event => {
  const button = event.target.closest("[data-sidebar-toggle]");
  const shell = event.target.closest(".work-shell");
  if (button && shell) toggleRail(shell, !shell.classList.contains("sidebar-expanded"));
  else if (shell && !shell.classList.contains("sidebar-expanded") &&
      window.matchMedia("(max-width:760px)").matches && event.target.closest("summary.work-nav-item")) {
    event.preventDefault();
    toggleRail(shell, true);
    event.target.closest("details").open = true;
  } else if (shell?.classList.contains("sidebar-expanded") && !event.target.closest(".work-sidebar")) {
    toggleRail(shell, false);
  }
});
document.addEventListener("keydown", event => {
  const shell = document.querySelector(".work-shell.sidebar-expanded");
  if (event.key === "Escape" && shell) {
    toggleRail(shell, false);
    shell.querySelector("[data-sidebar-toggle]")?.focus();
  }
});
