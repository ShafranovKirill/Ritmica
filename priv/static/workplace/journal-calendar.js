import {t} from "./translations.js";
import {JournalBookingPreview} from "./journal-booking-preview.js";
import {JournalSlotPicker, branchOpenAt, freeWindowAt, slotWallTime} from "./journal-slot-picker.js";

const journalColors = {
  waiting: ["var(--calendar-aqua)", t("Светло-бирюзовый")], acknowledged: ["var(--calendar-blue)", t("Голубой")],
  arrived: ["var(--calendar-green)", t("Светло-зелёный")], completed: ["var(--calendar-sage)", t("Шалфейный")],
  cancelled: ["var(--calendar-gray)", t("Серый")], no_show: ["var(--calendar-rose)", t("Розовый")],
  payment_hold: ["var(--calendar-sand)", t("Песочный")], confirmed: ["var(--calendar-aqua)", t("Светло-бирюзовый")]
};
const resourceColors = [
  ["var(--calendar-sky)", t("Светло-голубой")], ["var(--calendar-lilac)", t("Сиреневый")], ["var(--calendar-mint)", t("Мятный")],
  ["var(--calendar-peach)", t("Персиковый")], ["var(--calendar-pink)", t("Светло-розовый")], ["var(--calendar-slate)", t("Серо-голубой")]
];

function staffHeading(resource, day, dateLabel) {
  const editable = resource.extendedProps?.scheduleActions;
  const label = document.createElement(editable ? "button" : "span");
  label.className = "journal-staff-heading";
  if (editable) {
    label.type = "button";
    label.id = `journal-staff-${resource.id}-${day}`;
    label.setAttribute("popovertarget", `${label.id}-menu`);
    label.setAttribute("aria-label", [t("График"), resource.title, dateLabel].filter(Boolean).join(" "));
  }
  if (dateLabel) {
    label.classList.add("journal-week-staff-heading");
    label.textContent = dateLabel;
    return label;
  }
  const badge = document.createElement("span");
  badge.className = "staff-avatar staff-avatar-small";
  badge.setAttribute("aria-hidden", "true");
  badge.textContent = resource.title.trim().split(/\s+/).slice(0, 2).map(part => part[0]).join("");
  if (resource.extendedProps?.photo) {
    const photo = document.createElement("img");
    photo.alt = "";
    photo.src = resource.extendedProps.photo;
    badge.append(photo);
  }
  const name = document.createElement("span");
  name.className = "journal-staff-name";
  name.textContent = resource.title;
  if (resource.extendedProps?.position) {
    const position = document.createElement("small");
    position.textContent = resource.extendedProps.position;
    name.append(position);
  }
  label.append(badge, name);
  return label;
}

function calendarHours(data) {
  const hours = data.openingHours;
  const weekday = new Date(data.day + "T12:00:00Z").getUTCDay() || 7;
  const days = data.view === "week" ? Object.values(hours) : [hours[weekday]];
  const open = days.filter(day => day.enabled === "true");
  const starts = open.map(day => day.from), ends = open.map(day => day.to);
  const intervals = [...data.events, ...(data.manualWindows ?? [])];
  if (!data.windowsMode) intervals.push(...data.workingWindows);
  for (const {start, end} of intervals) {
    const overnight = start.slice(0, 10) !== end.slice(0, 10);
    starts.push(overnight && end.slice(11, 16) !== "00:00" ? "00:00" : start.slice(11, 16));
    ends.push(overnight ? "24:00" : end.slice(11, 16));
  }
  // EventCalendar spaces the half-hour labels relative to the first visible slot.
  const firstStart = starts.sort()[0] ?? "09:00";
  return {slotMinTime: firstStart.slice(0, 2) + ":00", slotMaxTime: ends.sort().at(-1) ?? "21:00"};
}

export const journalCalendar = {
  mounted() {
    this.interactions = new AbortController();
    const {signal} = this.interactions;
    this.preview = new JournalBookingPreview(this.el, (...args) => this.pushEvent(...args));
    this.slots = new JournalSlotPicker(
      this.el,
      () => this.data,
      (x, y) => this.calendar?.dateFromPoint(x, y),
      selection => {
        const interval = freeWindowAt(this.data, selection.staff_id, selection.starts);
        this.remember(interval ? `journal-slot-${selection.staff_id}-${interval.start}` :
          document.getElementById("journal-actions") ? "journal-actions" : "journal-new-booking");
        if (["group-schedule", "personal-schedule"].includes(selection.kind)) {
          const opener = interval && document.getElementById(`journal-slot-${selection.staff_id}-${interval.start}`);
          if (opener) {
            opener.dataset.groupScheduleOpener = "true";
            opener.focus({preventScroll: true});
          }
        }
        this.pushEvent("calendar-new", selection);
      },
      signal
    );
    this.el.addEventListener("scroll", event => this.preview.onScroll(event), {capture: true, signal});
    this.el.closest("#work-journal").addEventListener("click", event => {
      const cancel = event.target.closest("[data-cancel-break]");
      if (cancel && this.breakSelection) this.cancelBreak(cancel);
    }, {signal});
    this.updateCalendar();
  },

  updated() {
    this.updateCalendar();
  },

  destroyed() {
    this.interactions.abort();
    this.slots.close();
    this.preview.close();
    if (this.calendar) window.EventCalendar.destroy(this.calendar);
  },

  remember(id) {
    this.el.dispatchEvent(new CustomEvent("journal:open", {bubbles: true, detail: id}));
  },

  openEvent(id) {
    this.remember(`journal-event-${id}`);
    this.pushEvent("calendar-open", {id});
  },

  breakCard({key, start, end}) {
    const starts = start.slice(11, 16);
    const ends = end.slice(11, 16) === "00:00" && start.slice(0, 10) !== end.slice(0, 10)
      ? "24:00" : end.slice(11, 16);
    const interval = `${starts}–${ends}`;
    const card = document.createElement(key ? "button" : "div");
    card.className = "journal-calendar-break-card";

    const time = document.createElement("time");
    time.className = "journal-calendar-break-time";
    const finish = document.createElement("span");
    finish.textContent = "–" + ends;
    time.append(starts, finish);
    const label = document.createElement("span");
    label.className = "journal-calendar-break-label";
    label.textContent = t("Перерыв");
    card.append(time, label);

    if (key) {
      card.type = "button";
      card.setAttribute("aria-label", `${label.textContent} ${interval}`);
      card.setAttribute("popovertarget", "journal-break-menu");
      card.addEventListener("click", () => {
        const menu = this.el.closest("#work-journal").querySelector("#journal-break-menu");
        this.breakSelection = {key};
        menu.querySelector("[data-break-interval]").textContent = interval;
        menu.querySelector("[data-break-error]").hidden = true;
      });
    }

    return {domNodes: [card]};
  },

  cancelBreak(button) {
    const selection = this.breakSelection;
    const menu = button.closest("#journal-break-menu");
    button.disabled = true;
    this.pushEvent("calendar-cancel-break", {key: selection.key}, reply => {
      button.disabled = false;
      if (this.breakSelection !== selection) return;
      if (reply.ok) {
        menu.hidePopover();
        this.breakSelection = null;
        this.el.closest("#work-journal")?.querySelector("#journal-heading")?.focus({preventScroll: true});
      } else {
        const error = menu.querySelector("[data-break-error]");
        error.textContent = reply.error;
        error.hidden = false;
        button.focus({preventScroll: true});
      }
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
    if (!group && !props.reservation) header.append(this.preview.button(event));
    const service = document.createElement("span");
    service.className = "journal-event-title";
    service.textContent = group ? props.customer + " " + props.label : props.service;
    if (props.reservation) service.textContent += " " + props.label;
    card.append(header, service);
    return {domNodes: [card]};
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
      const [ruleColor, colorName] = color === "status" ? journalColors[props.status] :
        resourceColors[Number(props[color + "_id"]) % resourceColors.length];
      const chosenColor = props.customColor || props[color + "Color"];
      const custom = /^#[0-9a-f]{6}$/i.test(chosenColor);
      const backgroundColor = props.groupEmpty ? "var(--muted)" : custom ? chosenColor : ruleColor;
      return {
        ...event,
        backgroundColor: `color-mix(in srgb, ${backgroundColor} 18%, var(--surface))`,
        textColor: "var(--ink)",
        extendedProps: {...props, stripe: backgroundColor, end: event.end,
          colorLabel: props.groupEmpty ? t("Нет участников") : custom ? chosenColor : colorName + " — " + {status: t("по статусу визита"), service: t("по услуге"), performer: t("по сотруднику")}[color]}
      };
    });
    const windows = data.windows.map(interval => ({
      ...interval,
      extendedProps: {...interval.extendedProps, windowStart: interval.start, windowEnd: interval.end}
    }));
    const shifts = data.workingWindows.map(interval => ({
      ...interval, display: "background", backgroundColor: "var(--surface)", extendedProps: {working: true}
    }));
    const breaks = (data.breaks ?? []).map(interval => ({
      ...interval, display: "background", startEditable: false, backgroundColor: "var(--background)",
      extendedProps: {scheduleBreak: interval}
    }));
    const selected = data.selectedWindows.map(({person, starts, finish}) => ({
      resourceId: person, start: starts + "Z", end: finish + "Z", display: "background",
      extendedProps: {selectedTime: starts.slice(11, 16) + "–" + finish.slice(11, 16)}
    }));
    const calendarEvents = [...shifts, ...breaks, ...windows, ...(data.manualWindows ?? []), ...selected, ...events];
    const hours = calendarHours(data);
    const selectedDates = {date, firstDay: 1};
    const columnWidth = data.view === "week" ? "minmax(0, 1fr)" : data.resources.length > 4 ? "188px" : undefined;

    const previous = this.data;
    this.data = data;
    this.preview.close();
    this.slots.close();
    if (!this.calendar || previous.branch !== data.branch || previous.view !== data.view || previous.windowsMode !== data.windowsMode) {
      if (this.calendar) window.EventCalendar.destroy(this.calendar);
      this.calendar = window.EventCalendar.create(this.el, {
        ...selectedDates,
        view,
        timeZone: "UTC",
        locale: document.documentElement.lang,
        headerToolbar: false,
        allDaySlot: false,
        height: "var(--journal-calendar-height, calc(100dvh - 60px))",
        datesAboveResources: data.view === "week",
        dayHeaderFormat: date => {
          const weekday = date.toLocaleDateString(document.documentElement.lang, {weekday: "short"});
          const month = date.toLocaleDateString(document.documentElement.lang, {month: "short"});
          const resource = this.data.resources[0];
          if (this.data.view === "week" && this.data.resources.length === 1 && resource.extendedProps?.scheduleActions) {
            const heading = staffHeading(resource, slotWallTime(date).slice(0, 10),
              `${weekday} ${date.getDate()} ${month}`);
            return {domNodes: [heading]};
          }
          return {html: `<span class="journal-weekday">${weekday}</span> ${date.getDate()}<span class="journal-day-month"> ${month}</span>`};
        },
        resourceLabelContent: ({resource, date}) => ({
          domNodes: [staffHeading(resource, date ? slotWallTime(date).slice(0, 10) : this.data.day)]
        }),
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
        scrollTime: data.savedWindow?.time ?? hours.slotMinTime,
        pointer: data.view !== "list",
        editable: true,
        eventDurationEditable: false,
        eventStartEditable: true,
        resources: data.resources,
        events: calendarEvents,
        eventClassNames: ({event}) => {
          if (event.extendedProps.manualLabel) return ["journal-manual-window", ...(event.extendedProps.closed ? ["is-closed"] : [])];
          if (event.extendedProps.selectedTime) return ["journal-selected-window"];
          if (event.extendedProps.working) return ["journal-working-hours"];
          if (event.extendedProps.scheduleBreak) return ["journal-calendar-break"];
          if (event.display !== "pointer") return event.startEditable ? ["journal-movable"] : [];
          return (this.data.windowsMode ? this.data.editWindows && branchOpenAt(this.data, slotWallTime(event.start)) : freeWindowAt(this.data, event.resourceIds[0], slotWallTime(event.start)))
            ? ["journal-free-pointer"] : ["journal-hidden-pointer"];
        },
        displayEventTime: false,
        eventContent: ({event}) => {
          if (event.extendedProps.manualLabel) {
            const range = slotWallTime(event.start).slice(11, 16) + "–" + slotWallTime(event.end).slice(11, 16);
            const label = range + " · " + event.extendedProps.manualLabel;
            const editable = event.extendedProps.closed ? this.data.editClosures : this.data.editWindows;
            const button = editable &&
              document.getElementById("journal-manual-window-trigger")?.content.firstElementChild.cloneNode(true);
            if (!button) return {domNodes: [document.createTextNode(label)]};

            button.textContent = label;
            button.id = `journal-${event.id}-trigger`;
            button.addEventListener("click", () => {
              this.pushEvent("window-existing", {id: event.extendedProps.windowId, scope: "one"});
            });
            return {domNodes: [button]};
          }
          if (event.extendedProps.selectedTime) return {domNodes: [document.createTextNode("✓ " + event.extendedProps.selectedTime)]};
          if (event.extendedProps.working) return {domNodes: []};
          if (event.extendedProps.scheduleBreak) return this.breakCard(event.extendedProps.scheduleBreak);
          if (event.extendedProps.personalWindow) {
            const button = document.createElement("button");
            button.type = "button";
            button.id = `journal-event-${event.id}`;
            button.className = "journal-personal-window-control";
            const starts = event.extendedProps.windowStart.slice(11, 16);
            const label = document.createElement("span");
            label.textContent = starts + " +";
            button.append(label);
            button.setAttribute("aria-label", [t("Выбрать время"), starts, event.extendedProps.service, event.extendedProps.trainer].join(" "));
            button.onclick = eventObject => {
              eventObject.stopPropagation();
              this.openEvent(event.id);
            };
            return {domNodes: [button]};
          }
          if (event.display === "background") return this.slots.windowControl(event);
          if (event.display === "pointer") {
            const time = document.createElement("time");
            time.textContent = slotWallTime(event.start).slice(11, 16);
            const plus = document.createElement("span");
            plus.textContent = "+";
            return {domNodes: [time, plus]};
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
          if (event.extendedProps.manualLabel) {
            el.id = `journal-${event.id}`;
            const saved = this.data.savedWindow;
            const isSaved = saved && String(event.resourceIds[0]) === String(saved.person) &&
              slotWallTime(event.start).slice(0, 16) === `${saved.day}T${saved.time}`;
            if ((isSaved && saved.token !== this.lastWindowToken) || location.hash === "#" + el.id) {
              if (isSaved) this.lastWindowToken = saved.token;
              requestAnimationFrame(() => el.scrollIntoView({block: "center", inline: "nearest"}));
            }
          }
          if (event.display === "background" || event.display === "pointer") return;
          el.id = `journal-event-${event.id}`;
          el.tabIndex = 0;
          if (document.querySelector(".journal-save-result")?.dataset.visitId === String(event.id)) {
            requestAnimationFrame(() => el.scrollIntoView({block: "nearest", inline: "nearest"}));
          }
          el.setAttribute("role", "button");
          const time = event.extendedProps.start.slice(11, 16);
          el.setAttribute("aria-label", `${time} ${event.title} ${event.extendedProps.performer} ${event.extendedProps.label}`);
        },
        eventClick: ({event, jsEvent}) => {
          if (event.display !== "background" && !jsEvent.target.closest(".journal-booking-clock")) this.openEvent(event.id);
        },
        eventDragStart: () => {
          this.preview.dragging = true;
          this.preview.close();
        },
        eventDragStop: () => {
          this.preview.dragging = false;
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
      this.calendar.setOption("events", calendarEvents);
      if (data.savedWindow && previous.savedWindow?.token !== data.savedWindow.token) {
        this.calendar.setOption("scrollTime", data.savedWindow.time);
      }
    }
    this.hours = hours;
    this.signature = signature;
    this.color = color;
    this.el.classList.add("journal-calendar-ready");
    this.el.setAttribute("data-ready", "");
  }
};
