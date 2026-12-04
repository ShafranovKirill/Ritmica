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
      const trigger = document.getElementById(this.opener || `open-visit-${previousId}`);
      const fallback = document.getElementById("journal-heading") ?? this.el.querySelector(".work-alert a");
      (trigger ?? fallback)?.focus({preventScroll: true});
      this.opener = null;
    }
    document.body.classList.toggle("work-modal-open", Boolean(next));
  }
};

const journalColors = {
  waiting: ["#9bded7", "Светло-бирюзовый"], acknowledged: ["#9fbff3", "Голубой"],
  arrived: ["#94d4ae", "Светло-зелёный"], completed: ["#abc3b2", "Шалфейный"],
  cancelled: ["#bfc4ce", "Серый"], no_show: ["#e6a3ab", "Розовый"],
  payment_hold: ["#efcb8d", "Песочный"], confirmed: ["#9bded7", "Светло-бирюзовый"]
};
const resourceColors = [
  ["#a0c9df", "Светло-голубой"], ["#c9b0e1", "Сиреневый"], ["#a4d6bb", "Мятный"],
  ["#edc0a3", "Персиковый"], ["#dfadc5", "Светло-розовый"], ["#b4c0dc", "Серо-голубой"]
];

function journalDuration(minutes) {
  const format = (value, unit) => new Intl.NumberFormat("ru", {style: "unit", unit, unitDisplay: "long"}).format(value);
  return [minutes >= 60 && format(Math.floor(minutes / 60), "hour"),
    minutes % 60 > 0 && format(minutes % 60, "minute")].filter(Boolean).join(" ");
}

// EventCalendar exposes branch wall time through the local fields of its public Date.
function slotWallTime(date) {
  const part = value => String(value).padStart(2, "0");
  return `${date.getFullYear()}-${part(date.getMonth()+1)}-${part(date.getDate())}T${part(date.getHours())}:${part(date.getMinutes())}:00`;
}

function freeWindowAt(data, staff, starts) {
  const minutes = Number(starts.slice(11, 13)) * 60 + Number(starts.slice(14, 16));
  if (minutes % data.step !== 0) return null;
  return data.windows.find(interval => String(interval.resourceId) === String(staff) &&
    interval.start.slice(0, 19) <= starts && starts < interval.end.slice(0, 19));
}

function bookableStart(data, starts) {
  return (!data.earliest || starts >= data.earliest.slice(0, 19)) &&
    (!data.lastDay || starts.slice(0, 10) <= data.lastDay);
}

function calendarHours(data) {
  const intervals = [...data.workingWindows, ...data.events];
  if (!intervals.length) return {slotMinTime: "00:00", slotMaxTime: "24:00"};
  const hour = value => Number(value.slice(11, 13));
  let first = 24, last = 0;
  for (const {start, end} of intervals) {
    if (start.slice(0, 10) !== end.slice(0, 10)) {
      last = 24;
      if (end.slice(11, 19) !== "00:00:00") first = 0;
    }
    first = Math.min(first, hour(start));
    last = Math.max(last, hour(end) + (end.slice(14, 19) === "00:00" ? 0 : 1));
  }
  const clock = value => String(value).padStart(2, "0") + ":00";
  return {slotMinTime: clock(Math.max(0, first - 1)), slotMaxTime: clock(Math.min(24, Math.max(first + 1, last + 1)))};
}

const journalMoveConfirm = {
  mounted() {
    this.el.showModal();
    this.el.addEventListener("cancel", event => {
      event.preventDefault();
      this.pushEvent("cancel-move", {});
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

const journalCalendar = {
  mounted() {
    this.onSlotPress = event => {
      this.slotPress = event.isPrimary && event.button === 0 &&
        !event.target.closest(".ec-event:not(.ec-pointer), button, a, select, [popover]") ?
        {x: event.clientX, y: event.clientY} : null;
    };
    this.onSlotClick = event => {
      const press = this.slotPress;
      this.slotPress = null;
      if (!press || Math.hypot(event.clientX - press.x, event.clientY - press.y) > 5 ||
          event.target.closest(".ec-event:not(.ec-pointer), button, a, select, [popover]")) return;
      const slot = this.calendar?.dateFromPoint(event.clientX, event.clientY);
      if (slot?.resource && !slot.disabled && !slot.allDay && this.el.contains(slot.dayEl)) {
        this.showSlotMenu(String(slot.resource.id), slotWallTime(slot.date), slot.dayEl, event);
      }
    };
    this.onCalendarScroll = event => {
      if (this.preview && !this.preview.contains(event.target)) this.closePreview();
    };
    this.el.addEventListener("scroll", this.onCalendarScroll, true);
    this.el.addEventListener("pointerdown", this.onSlotPress, true);
    // Open on the completed click. Showing an auto popover inside EventCalendar's
    // pointerup callback lets the same gesture light-dismiss it in Chromium.
    this.el.addEventListener("click", this.onSlotClick, true);
    this.updateCalendar();
  },

  updated() {
    this.updateCalendar();
  },

  destroyed() {
    this.el.removeEventListener("scroll", this.onCalendarScroll, true);
    this.el.removeEventListener("pointerdown", this.onSlotPress, true);
    this.el.removeEventListener("click", this.onSlotClick, true);
    this.slotMenu?.remove();
    this.closePreview();
    if (this.calendar) window.EventCalendar.destroy(this.calendar);
  },

  remember(id) {
    this.el.dispatchEvent(new CustomEvent("journal:open", {bubbles: true, detail: id}));
  },

  openEvent(id) {
    this.remember(`journal-event-${id}`);
    this.pushEvent("calendar-open", {id});
  },

  closePreview() {
    clearTimeout(this.previewTimer);
    this.preview?.remove();
    this.preview = null;
  },

  schedulePreviewClose(anchor) {
    clearTimeout(this.previewTimer);
    this.previewTimer = setTimeout(() => {
      const panel = this.preview;
      if (panel && !panel.matches(":hover, :focus-within") &&
          !anchor.matches(":hover, :focus") && !panel.querySelector("form:not([hidden])")) this.closePreview();
    }, 220);
  },

  showPreview(anchor, event, moveFocus = false) {
    clearTimeout(this.previewTimer);
    const id = String(event.id);
    if (this.preview?.dataset.booking === id && this.preview.matches(":popover-open")) {
      if (moveFocus) this.preview.focus();
      return;
    }
    this.closePreview();
    const props = event.extendedProps;
    const panel = document.getElementById("journal-booking-preview").content.firstElementChild.cloneNode(true);
    this.preview = panel;
    panel.dataset.booking = id;
    panel.tabIndex = -1;
    const message = panel.querySelector(".booking-preview-message");
    const reason = panel.querySelector("form");
    const options = [...panel.querySelectorAll("[data-status]")];
    const time = props.start.slice(11, 16) + " – " + props.end.slice(11, 16);
    panel.querySelector(".booking-preview-client").textContent = props.customer;
    panel.querySelector(".booking-preview-time").textContent = time;
    const color = panel.querySelector(".booking-preview-color");
    color.style.setProperty("--entry-color", props.stripe);
    color.textContent = props.colorLabel;
    panel.onpointerenter = () => clearTimeout(this.previewTimer);
    panel.onpointerleave = panel.onfocusout = () => this.schedulePreviewClose(anchor);
    panel.addEventListener("toggle", () => {
      if (!panel.matches(":popover-open") && this.preview === panel) this.closePreview();
    });
    this.el.append(panel);
    panel.showPopover();

    const place = () => {
      const rect = anchor.getBoundingClientRect();
      let x = rect.right + panel.offsetWidth + 6 <= innerWidth ? rect.right + 3 : rect.left - panel.offsetWidth - 3;
      panel.style.left = Math.max(4, Math.min(x, innerWidth - panel.offsetWidth - 4)) + "px";
      panel.style.top = Math.max(4, Math.min(rect.top, innerHeight - panel.offsetHeight - 4)) + "px";
    };
    place();
    if (moveFocus) panel.focus();

    this.pushEvent("calendar-booking-details", {id}, details => {
      if (this.preview !== panel) return;
      if (!details.ok) {
        message.textContent = details.error || "Не удалось загрузить запись.";
        return;
      }
      message.textContent = "";
      panel.querySelector(".booking-preview-time").textContent = time + " · " + journalDuration(details.durationMinutes);
      for (const row of panel.querySelectorAll("[data-money]")) {
        const amount = details[row.dataset.money];
        row.hidden = false;
        row.querySelector("dd").textContent = amount ?? "Нет данных";
      }
      const update = () => {
        for (const option of options) {
          option.disabled = !details.allowed.includes(option.dataset.status) || details.status === option.dataset.status;
          option.setAttribute("aria-pressed", String(details.status === option.dataset.status));
        }
      };
      const save = status => {
        for (const option of options) option.disabled = true;
        reason.querySelector("button").disabled = true;
        message.textContent = "Сохраняем…";
        this.pushEvent("calendar-booking-status", {
          id, status, revision: details.revision, key: details.key, reason: reason.elements.reason.value
        }, reply => {
          if (this.preview !== panel) return;
          if (reply.ok) this.closePreview();
          else {
            message.textContent = reply.error || "Не удалось изменить статус.";
            reason.querySelector("button").disabled = false;
            update();
            place();
          }
        });
      };
      for (const option of options) option.onclick = () => {
        reason.hidden = option.dataset.status !== "no_show";
        if (reason.hidden) save(option.dataset.status);
        else { place(); reason.elements.reason.focus(); }
      };
      reason.onsubmit = e => { e.preventDefault(); save("no_show"); };
      update();
      place();
    });
  },

  gridCard(event) {
    const props = event.extendedProps;
    const group = String(event.id).startsWith("group-");
    const card = document.createElement("div");
    card.className = "journal-grid-entry";
    card.style.setProperty("--entry-color", props.stripe);
    const header = document.createElement("div");
    header.className = "journal-card-header";
    const when = document.createElement("time");
    when.textContent = props.start.slice(11, 16);
    const end = document.createElement("span");
    end.className = "journal-event-end";
    end.textContent = "–" + props.end.slice(11, 16);
    when.append(end);
    header.append(when);
    if (!group) {
      const clock = document.createElement("button");
      clock.type = "button";
      clock.className = "journal-booking-clock";
      clock.setAttribute("aria-label", "Статус и детали записи на " + props.start.slice(11, 16));
      clock.setAttribute("aria-haspopup", "dialog");
      clock.onpointerenter = e => { if (e.pointerType === "mouse") this.showPreview(clock, event); };
      clock.onpointerleave = clock.onblur = () => this.schedulePreviewClose(clock);
      clock.onpointerdown = clock.onmousedown = clock.onkeydown = e => e.stopPropagation();
      clock.onclick = e => { e.stopPropagation(); this.showPreview(clock, event, true); };
      header.append(clock);
    }
    const service = document.createElement("span");
    service.className = "journal-event-title";
    service.textContent = group ? props.customer + " · " + props.label : props.service;
    card.append(header, service);
    return {domNodes: [card]};
  },

  showSlotMenu(staff, starts, anchor, point, choices = []) {
    if (!freeWindowAt(this.data, staff, starts)) return;
    this.slotMenu?.remove();

    const resource = this.data.resources.find(item => String(item.id) === String(staff));
    const menu = document.createElement("section");
    menu.className = "journal-slot-menu";
    menu.popover = "auto";
    menu.setAttribute("role", "dialog");
    menu.setAttribute("aria-label", "Действия свободного времени");
    const context = document.createElement("strong");
    context.textContent = resource.title;
    const time = document.createElement(choices.length ? "select" : "span");
    if (choices.length) {
      time.setAttribute("aria-label", "Время начала");
      for (const value of choices) time.add(new Option(value.slice(11, 16), value));
      time.value = starts;
    } else {
      time.textContent = starts.slice(11, 16);
    }
    menu.append(context, time);
    for (const [kind, label] of [["booking", "Запись"], ["break", "Перерыв"]]) {
      const action = document.createElement("button");
      action.type = "button";
      action.dataset.slotAction = kind;
      action.textContent = label;
      action.onclick = () => {
        const selected = choices.length ? time.value : starts;
        if (!freeWindowAt(this.data, staff, selected)) return;
        menu.hidePopover();
        this.remember("journal-new-booking");
        this.pushEvent("calendar-new", {starts: selected, staff_id: String(staff), kind});
      };
      menu.append(action);
    }
    const updateBooking = () => {
      const booking = menu.querySelector('[data-slot-action="booking"]');
      booking.disabled = !bookableStart(this.data, choices.length ? time.value : starts);
      booking.dataset.tooltip = booking.disabled ? "Время вне доступного периода записи" : "";
    };
    updateBooking();
    if (choices.length) time.addEventListener("change", updateBooking);
    menu.addEventListener("toggle", event => {
      if (event.newState === "closed") menu.remove();
    });
    this.el.append(menu);
    this.slotMenu = menu;
    menu.showPopover();
    const rect = anchor.getBoundingClientRect();
    const x = point?.clientX ?? rect.left;
    const y = point?.clientY ?? rect.top;
    menu.style.left = `${Math.max(8, Math.min(x, innerWidth - menu.offsetWidth - 8))}px`;
    menu.style.top = `${Math.max(8, Math.min(y + 8, innerHeight - menu.offsetHeight - 8))}px`;
    (choices.length ? time : menu.querySelector("button:enabled")).focus({preventScroll: true});
  },

  windowControl(event) {
    const staff = String(event.resourceIds[0]);
    const start = event.extendedProps.windowStart;
    const end = event.extendedProps.windowEnd;
    // Snap to the same midnight-aligned grid as EventCalendar, including a shift
    // starting between two ticks or a window opening immediately after a visit.
    const dayStart = Date.parse(start.slice(0, 10) + "T00:00:00Z");
    const step = this.data.step * 60000;
    const first = dayStart + Math.ceil((Date.parse(start) - dayStart) / step) * step;
    const choices = [];
    const limit = Date.parse(end);
    for (let tick = first; tick < limit; tick += step) {
      choices.push(new Date(tick).toISOString().slice(0, 19));
    }
    if (!choices.length) return {domNodes: []};
    const button = document.createElement("button");
    button.type = "button";
    button.className = "journal-window-control";
    const person = this.data.resources.find(item => String(item.id) === staff);
    button.textContent = `Выбрать время · ${person?.title ?? ""} · ${start.slice(8,10)}.${start.slice(5,7)} · ${choices[0].slice(11,16)}–${end.slice(11,16)}`;
    button.onclick = event => {
      event.stopPropagation();
      this.showSlotMenu(staff, choices[0], button, null, choices);
    };
    return {domNodes: [button]};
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
    const step = data.scale;
    const events = data.events.map(event => {
      const props = event.extendedProps;
      const [backgroundColor, colorName] = color === "status" ? journalColors[props.status] :
        resourceColors[Number(props[color + "_id"]) % resourceColors.length];
      return {
        ...event,
        backgroundColor: `color-mix(in srgb, ${backgroundColor} 18%, var(--surface))`,
        textColor: "var(--ink)",
        extendedProps: {...props, stripe: backgroundColor, end: event.end,
          colorLabel: colorName + " — " + {status: "по статусу визита", service: "по услуге", performer: "по сотруднику"}[color]}
      };
    });
    const windows = data.windows.map(interval => ({
      ...interval,
      extendedProps: {windowStart: interval.start, windowEnd: interval.end}
    }));
    const shifts = data.workingWindows.map(interval => ({
      ...interval, display: "background", backgroundColor: "var(--surface)", extendedProps: {working: true}
    }));
    const hours = calendarHours(data);
    const selectedDates = {date, firstDay: 1};
    const columnWidth = data.view === "week" ? "minmax(0, 1fr)" : data.resources.length > 4 ? "188px" : undefined;

    const previous = this.data;
    this.data = data;
    this.closePreview();
    this.slotMenu?.remove();
    if (!this.calendar || previous.branch !== data.branch || previous.view !== data.view) {
      if (this.calendar) window.EventCalendar.destroy(this.calendar);
      this.calendar = window.EventCalendar.create(this.el, {
        ...selectedDates,
        view,
        timeZone: "UTC",
        locale: "ru-RU",
        headerToolbar: false,
        allDaySlot: false,
        height: view === "listDay" ? "auto" : "var(--journal-calendar-height, calc(100dvh - 60px))",
        datesAboveResources: data.view === "week",
        dayHeaderFormat: date => {
          const weekday = date.toLocaleDateString("ru-RU", {weekday: "short"});
          const month = date.toLocaleDateString("ru-RU", {month: "short"});
          return {html: `<span class="journal-weekday">${weekday}</span> ${date.getDate()}<span class="journal-day-month"> ${month}</span>`};
        },
        resourceLabelContent: ({resource}) => {
          const label = document.createElement("span");
          label.className = "journal-staff-heading";
          const badge = document.createElement("span");
          badge.className = "journal-staff-initials";
          badge.style.setProperty("--staff-color", resourceColors[Number(resource.id) % resourceColors.length][0]);
          badge.setAttribute("aria-hidden", "true");
          badge.textContent = resource.title.trim().split(/\s+/).slice(0, 2).map(part => part[0]).join("");
          label.append(badge, document.createTextNode(resource.title));
          return {domNodes: [label]};
        },
        columnWidth,
        slotHeight: 18,
        slotDuration: {minutes: step},
        snapDuration: {minutes: data.step},
        slotLabelInterval: "00:30",
        slotLabelFormat: date => {
          const hour = String(date.getHours()).padStart(2, "0");
          const minute = String(date.getMinutes()).padStart(2, "0");
          const label = minute === "00" ? `<b>${hour}</b> ` : "";
          return {html: `${label}<small>${minute}</small>`};
        },
        ...hours,
        scrollTime: hours.slotMinTime,
        pointer: data.view !== "list",
        editable: true,
        eventDurationEditable: false,
        eventStartEditable: true,
        resources: data.resources,
        events: [...shifts, ...windows, ...events],
        eventClassNames: ({event}) => {
          if (event.extendedProps.working) return ["journal-working-hours"];
          if (event.display !== "pointer") return event.startEditable ? ["journal-movable"] : [];
          return freeWindowAt(this.data, event.resourceIds[0], slotWallTime(event.start))
            ? ["journal-free-pointer"] : ["journal-hidden-pointer"];
        },
        displayEventTime: false,
        eventContent: ({event}) => {
          if (event.extendedProps.working) return {domNodes: []};
          if (event.display === "background") return this.windowControl(event);
          if (event.display === "pointer") {
            const starts = slotWallTime(event.start);
            return starts.slice(11, 16) + (bookableStart(this.data, starts) ? "  ＋ Новый сеанс" : "  · Перерыв");
          }
          if (data.view !== "list") return this.gridCard(event);
          const props = event.extendedProps;
          const content = document.createElement("span");
          content.className = "journal-list-entry";
          for (const [kind, text] of [["time", props.start.slice(11, 16)], ["title", props.customer],
              ["service", props.service], ["performer", props.performer], ["status", props.label]]) {
            const part = document.createElement("span");
            part.className = "journal-event-" + kind;
            part.textContent = text;
            content.append(part);
          }
          return {domNodes: [content]};
        },
        eventDidMount: ({el, event}) => {
          if (event.display === "background" || event.display === "pointer") return;
          el.id = `journal-event-${event.id}`;
          el.tabIndex = 0;
          if (document.querySelector(".journal-save-result")?.dataset.visitId === String(event.id)) {
            requestAnimationFrame(() => el.scrollIntoView({block: "nearest", inline: "nearest"}));
          }
          el.setAttribute("role", "button");
          const time = event.extendedProps.start.slice(11, 16);
          el.setAttribute("aria-label", `${time} · ${event.title} · ${event.extendedProps.performer} · ${event.extendedProps.label}`);
        },
        eventClick: ({event, jsEvent}) => {
          if (event.display !== "background" && !jsEvent.target.closest(".journal-booking-clock")) this.openEvent(event.id);
        },
        eventDrop: ({event, oldEvent, revert}) => {
          const staff = String(event.resourceIds[0]);
          const starts = slotWallTime(event.start);
          revert();
          if (starts === slotWallTime(oldEvent.start) && staff === String(oldEvent.resourceIds[0])) return;
          this.remember(`journal-event-${event.id}`);
          this.pushEvent("calendar-move", {id: event.id, starts, staff_id: staff});
        }
      });
    } else {
      if (previous.step !== data.step) this.calendar.setOption("snapDuration", {minutes: data.step});
      if (previous.scale !== data.scale) this.calendar.setOption("slotDuration", {minutes: step});
      for (const [option, value] of Object.entries(hours)) {
        if (this.hours[option] !== value) this.calendar.setOption(option, value);
      }
      for (const [option, value] of Object.entries(selectedDates)) {
        if (previous.day !== data.day) this.calendar.setOption(option, value);
      }
      if (JSON.stringify(previous.resources) !== JSON.stringify(data.resources)) {
        this.calendar.setOption("resources", data.resources);
        this.calendar.setOption("columnWidth", columnWidth);
      }
      this.calendar.setOption("events", [...shifts, ...windows, ...events]);
    }
    this.hours = hours;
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

const bookingEditor = {
  mounted() {
    this.onClick = event => {
      const tab = event.target.closest("[data-booking-tab]");
      if (tab) this.selectPanel(tab.dataset.bookingTab);
      if (event.target.closest("[data-booking-submit]")) this.checkBooking(event);
    };
    this.onKeydown = event => {
      const tab = event.target.closest("[data-booking-tab]");
      if (!tab || !["ArrowLeft", "ArrowRight", "Home", "End"].includes(event.key)) return;
      const tabs = [...this.el.querySelectorAll("[data-booking-tab]")];
      let index = tabs.indexOf(tab) + (event.key === "ArrowLeft" ? -1 : 1);
      if (event.key === "Home") index = 0;
      if (event.key === "End") index = tabs.length - 1;
      const next = tabs[(index + tabs.length) % tabs.length];
      event.preventDefault();
      this.selectPanel(next.dataset.bookingTab);
      next.focus();
    };
    this.onSubmit = event => {
      if (event.target.matches(".booking-fields")) this.checkBooking(event);
    };
    this.onInvalid = event => {
      // A native submit can validate several hidden panels in the same pass.
      if (!event.target.closest(".booking-fields")) return;
      event.preventDefault();
      if (this.showingInvalid) return;
      this.showingInvalid = true;
      queueMicrotask(() => { this.showingInvalid = false; });
      this.showIssue(event.target.closest("[data-booking-panel]").dataset.bookingPanel,
        event.target.validationMessage, event.target);
    };
    this.onInput = () => {
      this.el.querySelector("[data-booking-validation]").hidden = true;
    };
    this.el.addEventListener("click", this.onClick, true);
    this.el.addEventListener("keydown", this.onKeydown);
    this.el.addEventListener("submit", this.onSubmit, true);
    this.el.addEventListener("invalid", this.onInvalid, true);
    this.el.addEventListener("input", this.onInput);
    this.updated();
  },

  updated() {
    if (this.source !== this.el.dataset.source) {
      this.source = this.el.dataset.source;
      this.panel = this.el.dataset.initialPanel;
    }
    this.selectPanel(this.panel);
  },

  selectPanel(panel) {
    if (this.panel !== panel) this.el.querySelector(".booking-workspace").scrollTop = 0;
    this.panel = this.el.dataset.panel = panel;
    for (const tab of this.el.querySelectorAll("[data-booking-tab]")) {
      const active = tab.dataset.bookingTab === panel;
      tab.setAttribute("aria-selected", String(active));
      tab.tabIndex = active ? 0 : -1;
    }
  },

  showIssue(panel, text, field) {
    this.selectPanel(panel);
    const message = this.el.querySelector("[data-booking-validation]");
    message.textContent = text;
    message.hidden = false;
    field?.focus();
  },

  checkBooking(event) {
    const form = this.el.querySelector(".booking-fields");
    // Run in workflow order, including empty search results with no radio inputs.
    for (const [panel, name, message] of [
      ["time", "performer", "Выберите сотрудника."],
      ["time", "day", "Укажите дату записи."],
      ["time", "time", "Укажите время начала."],
      ["service", "service", "Выберите услугу."],
      ["customer", "customer", "Выберите клиента или создайте нового."]
    ]) {
      const section = this.el.querySelector(`[data-booking-panel="${panel}"]`);
      if (!section) continue;
      const field = form.querySelector(`[name="entry[${name}]"]`);
      const radio = panel !== "time";
      if (radio ? form.querySelector(`input[name="entry[${name}]"]:checked`) : field?.validity.valid) continue;
      event.preventDefault();
      event.stopImmediatePropagation();
      this.showIssue(panel, message, (field?.type !== "hidden" && field) || section.querySelector("input,button"));
      return;
    }
  },

  destroyed() {
    this.el.removeEventListener("click", this.onClick, true);
    this.el.removeEventListener("keydown", this.onKeydown);
    this.el.removeEventListener("submit", this.onSubmit, true);
    this.el.removeEventListener("invalid", this.onInvalid, true);
    this.el.removeEventListener("input", this.onInput);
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
    hooks: {JournalMoveConfirm: journalMoveConfirm, BookingEditor: bookingEditor, CommentDraft: commentDraft, Workplace: workplace, AdminForms: adminForms, JournalCalendar: journalCalendar, GroupSheet: groupSheet}
  });
  socket.connect();
}

class SidebarCalendar extends HTMLElement {
  static observedAttributes = ["data-day", "data-journal", "data-week-start"];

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
          a[aria-current], a.in-week {background:var(--brand); color:var(--on-primary); font-weight:700}
          :host([data-week-start]) .grid {column-gap:0}
          a.in-week {border-radius:0}
          a.in-week:nth-child(7n+1) {border-radius:.4rem 0 0 .4rem}
          a.in-week:nth-child(7n) {border-radius:0 .4rem .4rem 0}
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
    const end = new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth() + 1, 1));
    const weekStart = this.dataset.weekStart;
    let weekEnd;
    if (weekStart) {
      const sunday = new Date(weekStart + "T00:00:00Z");
      sunday.setUTCDate(sunday.getUTCDate() + 6);
      weekEnd = sunday.toISOString().slice(0, 10);
      // Complete the first and last rows so a week can span two months.
      date.setUTCDate(date.getUTCDate() - (date.getUTCDay() + 6) % 7);
      end.setUTCDate(end.getUTCDate() + (8 - end.getUTCDay()) % 7);
    }
    while (date < end) {
      const iso = date.toISOString().slice(0,10);
      const link = document.createElement("a");
      const url = new URL(this.dataset.journal, location.origin);
      url.searchParams.set("day", iso);
      if (weekStart) url.searchParams.set("view", "week");
      link.href = url.href;
      link.textContent = date.getUTCDate();
      link.setAttribute("aria-label", date.toLocaleDateString("ru", {dateStyle:"full", timeZone:"UTC"}));
      if (iso === this.selected.toISOString().slice(0,10)) link.setAttribute("aria-current", "date");
      if (weekStart && iso >= weekStart && iso <= weekEnd) link.classList.add("in-week");
      if (!weekStart && date.getUTCDate() === 1) link.style.gridColumnStart = (date.getUTCDay()+6)%7+1;
      days.append(link);
      date.setUTCDate(date.getUTCDate()+1);
    }
  }
}
customElements.define("ritmica-calendar", SidebarCalendar);

function syncJournalRail(shell) {
  const button = shell?.querySelector("[data-journal-rail]");
  if (!button) return;
  const mobile = window.matchMedia("(max-width:760px)").matches;
  const expanded = mobile ? shell.classList.contains("sidebar-expanded") : !shell.classList.contains("journal-rail-compact");
  button.setAttribute("aria-expanded", String(expanded));
}

function toggleRail(shell, expanded) {
  shell.classList.toggle("sidebar-expanded", expanded);
  shell.querySelector("[data-sidebar-toggle]")?.setAttribute("aria-expanded", String(expanded));
  syncJournalRail(shell);
}
document.addEventListener("click", event => {
  const button = event.target.closest("[data-sidebar-toggle]");
  const shell = event.target.closest(".work-shell");
  if (shell && event.target.closest("[data-journal-rail]")) {
    if (window.matchMedia("(max-width:760px)").matches) {
      toggleRail(shell, !shell.classList.contains("sidebar-expanded"));
    } else {
      shell.classList.toggle("journal-rail-compact");
      syncJournalRail(shell);
    }
    return;
  }
  if (shell?.classList.contains("journal-rail-compact") && event.target.closest("summary.work-nav-item") &&
      !window.matchMedia("(max-width:760px)").matches) {
    event.preventDefault();
    shell.classList.remove("journal-rail-compact");
    event.target.closest("details").open = true;
    syncJournalRail(shell);
    return;
  }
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

document.addEventListener("click", event => {
  for (const menu of document.querySelectorAll(".journal-topline details.journal-pop[open]")) {
    if (!menu.contains(event.target) || event.target.closest("a[href]")) menu.open = false;
  }
});
document.addEventListener("submit", event => {
  const menu = event.target.closest(".journal-topline details.journal-pop");
  if (menu) menu.open = false;
});
document.addEventListener("keydown", event => {
  if (event.key !== "Escape") return;
  const menu = document.querySelector(".journal-topline details.journal-pop[open]");
  if (menu) {
    menu.open = false;
    menu.querySelector("summary").focus();
  }
});
window.matchMedia("(max-width:760px)").addEventListener("change", () => syncJournalRail(document.querySelector(".work-shell")));

// A single top-layer tooltip also works inside scroll containers, dialogs and popovers.
function installWorkTooltip() {
  const tip = document.createElement("div");
  tip.id = "work-tooltip";
  tip.className = "work-tooltip";
  tip.popover = "manual";
  tip.setAttribute("role", "tooltip");
  let trigger, timer;

  function close() {
    clearTimeout(timer);
    if (tip.matches(":popover-open")) tip.hidePopover();
    if (trigger) {
      const ids = (trigger.getAttribute("aria-describedby") || "").split(/\s+/).filter(id => id && id !== tip.id);
      if (ids.length) trigger.setAttribute("aria-describedby", ids.join(" "));
      else trigger.removeAttribute("aria-describedby");
    }
    trigger = null;
  }

  function show(el, delay) {
    if (el === trigger && tip.matches(":popover-open")) {
      clearTimeout(timer);
      return;
    }
    close();
    trigger = el;
    timer = setTimeout(() => {
      if (!el.isConnected || !el.dataset.tooltip || !el.getClientRects().length) return close();
      (el.closest("dialog:modal") || document.body).append(tip);
      tip.textContent = el.dataset.tooltip;
      tip.showPopover();
      const bounds = el.getBoundingClientRect();
      const {width, height} = tip.getBoundingClientRect();
      const center = bounds.left + bounds.width / 2;
      const left = Math.max(8, Math.min(center - width / 2, innerWidth - width - 8));
      const below = bounds.top < height + 12;
      tip.toggleAttribute("data-below", below);
      tip.style.left = left + "px";
      tip.style.top = (below ? bounds.bottom + 7 : bounds.top - height - 7) + "px";
      tip.style.setProperty("--arrow-x", Math.max(7, Math.min(width - 7, center - left)) + "px");
      el.setAttribute("aria-describedby", [el.getAttribute("aria-describedby"), tip.id].filter(Boolean).join(" "));
    }, delay);
  }

  function anchor(event) {
    return event.composedPath().find(node => node.dataset?.tooltip);
  }
  document.addEventListener("pointerover", event => {
    if (event.pointerType === "touch") return;
    if (event.target === tip) return clearTimeout(timer);
    const el = anchor(event);
    if (el && !el.contains(event.relatedTarget)) show(el, 350);
  });
  document.addEventListener("pointerout", event => {
    if ((event.target === tip || anchor(event) === trigger) && trigger &&
        !trigger.contains(event.relatedTarget) && event.relatedTarget !== tip) {
      clearTimeout(timer);
      timer = setTimeout(close, 150);
    }
  });
  document.addEventListener("focusin", event => {
    const el = anchor(event);
    if (el && el.matches(":focus-visible")) show(el, 0);
  });
  document.addEventListener("focusout", event => { if (anchor(event) === trigger) close(); });
  document.addEventListener("pointerdown", close);
  document.addEventListener("keydown", event => { if (event.key === "Escape") close(); });
  document.addEventListener("scroll", close, true);
  window.addEventListener("resize", close);
  window.addEventListener("phx:page-loading-start", close);
}
installWorkTooltip();
