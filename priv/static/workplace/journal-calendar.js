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

export const journalCalendar = {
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
          this.pushEventTo("#journal-move-editor", "calendar-move", {id: event.id, starts, staff_id: staff});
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
