import {t} from "./translations.js";
import {JournalBookingPreview} from "./journal-booking-preview.js";
import {JournalSlotPicker, branchOpenAt, freeWindowAt, slotWallTime} from "./journal-slot-picker.js";

const journalColors = {
  waiting: "var(--calendar-aqua)", acknowledged: "var(--calendar-blue)",
  arrived: "var(--calendar-green)", completed: "var(--calendar-sage)",
  cancelled: "var(--calendar-gray)", no_show: "var(--calendar-rose)",
  payment_hold: "var(--calendar-sand)", confirmed: "var(--calendar-aqua)"
};
const resourceColors = [
  "var(--calendar-sky)", "var(--calendar-lilac)", "var(--calendar-mint)",
  "var(--calendar-peach)", "var(--calendar-pink)", "var(--calendar-slate)"
];
const mobileSpaces = "(max-width:660px)";

function listEntry(props) {
  const row = document.getElementById("journal-list-row").content.firstElementChild.cloneNode(true);
  row.querySelector(".journal-list-time strong").textContent = props.start.slice(11, 16);
  row.querySelector(".journal-list-time span").textContent = props.end.slice(11, 16);
  row.querySelector(".journal-list-details strong").textContent = props.reservation ? props.service : props.customer;
  row.querySelector(".journal-list-details span").textContent = props.reservation ? "" : props.service;
  row.querySelector(".journal-list-person").textContent = props.performer;
  const room = row.querySelector(".journal-list-room");
  if (room) room.textContent = props.room || "—";
  const status = row.querySelector(".journal-list-status");
  status.textContent = props.label;
  status.dataset.status = props.status;
  return row;
}

function entryColor(props, color) {
  const ruleColor = color === "status" ? journalColors[props.status] ?? journalColors.confirmed :
    resourceColors[(Number(props[color + "_id"]) || 0) % resourceColors.length];
  const chosenColor = color === "space" ? props.spaceColor : props.customColor || props[color + "Color"];
  const custom = /^#[0-9a-f]{6}$/i.test(chosenColor);
  const empty = props.groupEmpty && color !== "space";
  const backgroundColor = empty ? "var(--muted)" : custom ? chosenColor : ruleColor;
  return backgroundColor;
}

function renderColorLegend(data, events, color) {
  const list = document.getElementById("journal-color-legend");
  if (!list) return;
  const rows = new Map();
  function add(label, stripe) {
    if (!label || rows.has(stripe + ":" + label)) return;
    const item = document.createElement("li");
    item.style.setProperty("--entry-color", stripe);
    item.textContent = label;
    rows.set(stripe + ":" + label, item);
  }
  for (const props of data.colorLegend ?? []) {
    add(props.room || props.label, entryColor(props, color));
  }
  for (const event of events) {
    const props = event.extendedProps;
    if (props.groupEmpty && color !== "space") {
      add(t("Нет участников"), props.stripe);
    } else if (color !== "space" && /^#[0-9a-f]{6}$/i.test(props.customColor)) {
      add(t("Цвет задан вручную"), props.stripe);
    } else if (color === "space") {
      add(props.space_id ? props.room : t("Не указано"), props.stripe);
    } else if (color === "performer") {
      add(props.performer, props.stripe);
    } else if (color === "service") {
      add(String(event.id).startsWith("group-") || props.personalWindow ? event.title : props.service, props.stripe);
    }
  }
  list.replaceChildren(...rows.values());
  if (!rows.size) list.textContent = t("Нет записей за выбранный период");
}

// Use the busiest visible interval to size each column, with adjacent events sharing a lane.
function spaceColumns(resources, events) {
  const changes = new Map(resources.map(resource => [String(resource.id), []]));
  for (const event of events) {
    changes.get(String(event.resourceId)).push([event.start, 1], [event.end, -1]);
  }
  return Array.from(changes.values(), points => {
    let active = 0, lanes = 1;
    points.sort(([a, x], [b, y]) => a.localeCompare(b) || x - y);
    for (const [, delta] of points) {
      active += delta;
      lanes = Math.max(lanes, active);
    }
    return `minmax(${Math.max(165, lanes * 124)}px, ${lanes}fr)`;
  }).join(" ");
}

function spaceHeading(resource) {
  const {mode, capacity} = resource.extendedProps ?? {};
  const heading = document.createElement("span");
  heading.className = "journal-space-heading";
  heading.textContent = resource.title;
  if (mode) {
    const info = document.createElement("small");
    info.textContent = mode === "shared" ? t("Совместно") + " · " + capacity : t("Целиком");
    heading.append(info);
  }
  return heading;
}

function includesTime(interval, resourceId, starts) {
  return String(interval.resourceId) === String(resourceId) &&
    interval.start.slice(0, 19) <= starts && starts < interval.end.slice(0, 19);
}

function spaceOpenAt(data, space, starts) {
  const resource = data.resources.find(item => String(item.id) === space);
  return resource && !resource.extendedProps?.archived && /^[1-9]\d*$/.test(space) &&
    data.editSpaces !== false && branchOpenAt(data, starts) &&
    !(data.spaceClosures ?? []).some(interval => includesTime(interval, space, starts)) &&
    !(data.spaceLoads ?? []).some(interval =>
      (interval.used >= interval.capacity || resource.extendedProps?.mode === "exclusive") &&
      includesTime(interval, space, starts));
}

function spaceIntervalContent({start, end, used, capacity, label, exclusive}) {
  const content = document.createElement("span");
  const range = start.slice(11, 16) + "–" + end.slice(11, 16);
  const closed = used == null;
  content.className = closed ? "journal-space-closed-label" : "journal-space-load-label";
  content.textContent = closed ? t("Закрыто") : exclusive ? t("Занято") : `${used}/${capacity}`;
  content.title = (closed ? label || t("Закрыто") :
    exclusive ? t("Занято") : t("Занято") + " " + used + " " + t("из") + " " + capacity) + " · " + range;
  content.setAttribute("aria-label", content.title);
  return {domNodes: [content]};
}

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
  const intervals = [...data.events, ...(data.manualWindows ?? []), ...(data.spaceClosures ?? []), ...(data.spaceLoads ?? [])];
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

function clockMinutes(time) {
  const [hours, minutes] = time.split(":").map(Number);
  return hours * 60 + minutes;
}

export const journalCalendar = {
  mounted() {
    try {
      this.mountCalendar();
    } catch (error) {
      this.failCalendar(error);
    }
  },

  mountCalendar() {
    this.interactions = new AbortController();
    this.gridResize = new ResizeObserver(() => this.fitTimeGrid());
    const {signal} = this.interactions;
    this.mobileSpaces = matchMedia(mobileSpaces);
    this.mobileSpaces.addEventListener("change", () => {
      if (this.data?.spacesMode) this.updateCalendar();
    }, {signal});
    this.preview = new JournalBookingPreview(this.el, (...args) => this.pushEvent(...args));
    this.slots = new JournalSlotPicker(
      this.el,
      () => this.data,
      (x, y) => this.calendar?.dateFromPoint(x, y),
      selection => {
        const interval = freeWindowAt(this.data, selection.staff_id, selection.starts);
        this.remember(interval ? `journal-slot-${selection.staff_id}-${interval.start}` :
          "journal-new-booking");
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
    this.el.addEventListener("pointerdown", event => {
      this.spacePress = this.data?.spacesMode && event.isPrimary && event.button === 0 &&
        !event.target.closest(".ec-event:not(.ec-pointer), button, a")
        ? {x: event.clientX, y: event.clientY} : null;
    }, {signal});
    this.el.addEventListener("click", event => {
      const press = this.spacePress;
      this.spacePress = null;
      if (!this.data?.spacesMode || !press ||
          Math.hypot(event.clientX - press.x, event.clientY - press.y) > 5 ||
          event.target.closest(".ec-event:not(.ec-pointer), button, a")) return;
      const slot = this.calendar.dateFromPoint(event.clientX, event.clientY);
      if (!slot?.resource || slot.disabled || slot.allDay || !this.el.contains(slot.dayEl)) return;
      const starts = slotWallTime(slot.date);
      const space_id = String(slot.resource.id);
      if (!spaceOpenAt(this.data, space_id, starts)) return;
      this.remember("journal-new-booking");
      this.pushEvent("calendar-new", {starts, space_id, kind: "booking"});
    }, {signal});
    this.el.closest("#work-journal").addEventListener("click", event => {
      const cancel = event.target.closest("[data-cancel-break]");
      if (cancel && this.breakSelection) this.cancelBreak(cancel);
      if (event.target.closest("[data-journal-today]")) {
        this.jumpToNow = true;
        this.positionNow();
      }
    }, {capture: true, signal});
    this.updateCalendar();
  },

  updated() {
    this.updateCalendar();
  },

  destroyed() {
    this.interactions?.abort();
    this.gridResize?.disconnect();
    cancelAnimationFrame(this.fitFrame);
    cancelAnimationFrame(this.nowFrame);
    this.slots?.close();
    this.preview?.close();
    if (this.calendar) window.EventCalendar?.destroy(this.calendar);
  },

  remember(id) {
    this.el.dispatchEvent(new CustomEvent("journal:open", {bubbles: true, detail: id}));
  },

  openEvent(id) {
    this.remember(`journal-event-${id}`);
    this.pushEvent("calendar-open", {id});
  },

  fitTimeGrid() {
    const grid = this.el.querySelector(".ec-time-grid .ec-main");
    const header = grid?.querySelector(".ec-header");
    if (!header) return;
    const labels = grid.querySelectorAll(".ec-body > .ec-sidebar > .ec-slot").length;
    const slots = labels * Number(getComputedStyle(grid).getPropertyValue("--ec-slot-label-periodicity"));
    if (!slots) return;

    // Let EventCalendar size the cards, pointer and hit areas from the same time scale.
    const available = grid.getBoundingClientRect().height - header.getBoundingClientRect().height -
      (grid.offsetHeight - grid.clientHeight);
    const height = Math.max(this.data.spacesMode ? 33 : 18, available / slots);
    if (this.slotHeight !== height) {
      this.slotHeight = height;
      this.calendar.setOption("slotHeight", height);
      this.positionNow();
    }
  },

  positionNow() {
    cancelAnimationFrame(this.nowFrame);
    this.nowFrame = requestAnimationFrame(() => {
      const {day, scale} = this.data;
      const {now} = this.el.dataset;
      const grid = this.el.querySelector(".ec-time-grid .ec-main");
      if (!grid) return;
      if (!now?.startsWith(day + "T")) {
        grid.style.removeProperty("--journal-now-offset");
        return;
      }
      const minutes = clockMinutes(now.slice(11, 16));
      const first = clockMinutes(this.hours.slotMinTime);
      const last = clockMinutes(this.hours.slotMaxTime);
      const height = parseFloat(getComputedStyle(grid).getPropertyValue("--ec-slot-height"));
      const offset = (minutes - first) / scale * height;
      if (minutes >= first && minutes < last) {
        grid.style.setProperty("--journal-now-offset", offset + "px");
      } else {
        grid.style.removeProperty("--journal-now-offset");
      }
      if (this.jumpToNow) {
        this.jumpToNow = false;
        const header = grid.querySelector(".ec-header")?.offsetHeight ?? 0;
        grid.scrollTop = offset - (grid.clientHeight - header) / 2;
      }
    });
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
    header.append(this.preview.button(event));
    const service = document.createElement("span");
    service.className = "journal-event-title";
    service.textContent = group ? props.customer : props.personalWindow ? event.title : props.service;
    if (group && !this.data.spacesMode) service.textContent += " " + props.label;
    if (props.reservation) service.textContent += " " + props.label;
    const detail = document.createElement("span");
    detail.className = "journal-space-card-detail";
    if (this.data.spacesMode) {
      detail.textContent = props.performer || props.trainer;
    } else if (props.room) {
      service.textContent += " · " + props.room;
    }
    const count = document.createElement("span");
    if (this.data.spacesMode && !props.reservation && props.label) {
      count.className = group ? "journal-space-count" : "journal-space-status";
      count.textContent = props.label;
      if (group) count.setAttribute("aria-label", props.label + " " + t("записано"));
    }
    service.title = [service.textContent, detail.textContent, count.textContent].filter(Boolean).join(" · ");
    card.append(header, service);
    if (detail.textContent) card.append(detail);
    if (count.textContent) card.append(count);
    return {domNodes: [card]};
  },

  failCalendar(error) {
    this.el.classList.remove("journal-calendar-ready", "work-client-ready");
    this.el.classList.add("work-client-failed");
    this.el.removeAttribute("data-ready");
    if (error) console.error("Journal calendar failed", error);
  },

  updateCalendar() {
    if (!window.EventCalendar) return this.failCalendar();
    try {
      this.renderCalendar();
    } catch (error) {
      this.failCalendar(error);
    }
  },

  renderCalendar() {
    const signature = this.el.dataset.calendar;
    const color = this.el.dataset.color;
    const mobile = this.mobileSpaces.matches;
    if (!this.el.classList.contains("work-client-failed") &&
        signature === this.signature && color === this.color && mobile === this.mobile) {
      this.positionNow();
      this.el.setAttribute("data-ready", "");
      return;
    }

    const data = JSON.parse(signature);
    const spaces = data.spacesMode;
    if (spaces && mobile) {
      const selectedSpace = data.resources.find(item => String(item.id) === String(data.mobileSpaceId));
      data.resources = [selectedSpace ?? data.resources[0]].filter(Boolean);
    }
    const resourceIds = new Set(data.resources.map(resource => String(resource.id)));
    const spaceModes = new Map(data.resources.map(resource =>
      [String(resource.id), resource.extendedProps?.mode]));
    const spaceEvents = (intervals = []) => intervals.filter(interval => resourceIds.has(String(interval.resourceId)));
    this.el.classList.toggle("journal-calendar-spaces", Boolean(spaces));
    this.el.classList.toggle("journal-calendar-spaces-mobile", Boolean(spaces && mobile));
    const date = `${data.day}T00:00:00Z`;
    const view = spaces ? "resourceTimeGridDay" :
      {day: "resourceTimeGridDay", week: "resourceTimeGridWeek", list: "listDay"}[data.view];
    const step = data.scale;
    const events = (spaces ? spaceEvents(data.events) : data.events).map(event => {
      const props = event.extendedProps;
      const backgroundColor = entryColor(props, color);
      const withSpaceLoad = spaces && spaceModes.get(String(event.resourceId)) === "shared";
      return {
        ...event,
        ...(spaces ? {display: "auto"} : {}),
        backgroundColor: `color-mix(in srgb, ${backgroundColor} 18%, var(--surface))`,
        textColor: "var(--ink)",
        extendedProps: {...props, withSpaceLoad, stripe: backgroundColor, start: event.start, end: event.end}
      };
    });
    renderColorLegend(data, events, color);
    if (spaces && !mobile) {
      this.el.style.setProperty("--journal-space-columns", spaceColumns(data.resources, events));
    } else {
      this.el.style.removeProperty("--journal-space-columns");
    }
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
    const spaceBands = (intervals, kind) => spaceEvents(intervals).map((interval, index) => ({
      ...interval, id: `space-${kind}-${index}`, display: "background", startEditable: false,
      extendedProps: {spaceBand: kind, spaceInterval: {
        ...interval, exclusive: spaceModes.get(String(interval.resourceId)) === "exclusive"
      }}
    }));
    const calendarEvents = spaces
      ? [...spaceBands(data.spaceClosures, "closed"),
        ...spaceBands(data.spaceLoads, "load").filter(band =>
          !band.extendedProps.spaceInterval.exclusive ||
          !events.some(event => event.resourceId === band.resourceId &&
            event.start < band.end && band.start < event.end && event.extendedProps.status !== "cancelled")
        ), ...events]
      : [...shifts, ...breaks, ...windows, ...(data.manualWindows ?? []), ...selected, ...events];
    const hours = calendarHours(data);
    const selectedDates = {date, firstDay: 1};
    const columnWidth = spaces ? (mobile ? undefined : "minmax(160px, 1fr)") :
      data.view === "week" ? "minmax(0, 1fr)" : data.resources.length > 4 ? "minmax(188px, 1fr)" : undefined;

    const previous = this.data;
    this.data = data;
    this.preview.close();
    this.slots.close();
    if (!this.calendar || this.el.classList.contains("work-client-failed") ||
        previous.branch !== data.branch || previous.view !== data.view ||
        previous.spacesMode !== spaces || previous.windowsMode !== data.windowsMode) {
      if (this.calendar) window.EventCalendar.destroy(this.calendar);
      this.el.querySelector(":scope > ritmica-loading-watch")?.remove();
      this.slotHeight = spaces ? 33 : 18;
      this.calendar = window.EventCalendar.create(this.el, {
        ...selectedDates,
        view,
        timeZone: "UTC",
        locale: document.documentElement.lang,
        headerToolbar: false,
        allDaySlot: false,
        height: "var(--journal-calendar-height, calc(100dvh - 60px))",
        datesAboveResources: !spaces && data.view === "week",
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
          domNodes: [spaces ? spaceHeading(resource) :
            staffHeading(resource, date ? slotWallTime(date).slice(0, 10) : this.data.day)]
        }),
        columnWidth,
        slotHeight: this.slotHeight,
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
        pointer: spaces || data.view !== "list",
        slotEventOverlap: !spaces,
        editable: true,
        eventDurationEditable: false,
        eventStartEditable: true,
        resources: data.resources,
        events: calendarEvents,
        eventClassNames: ({event}) => {
          if (event.extendedProps.spaceBand) {
            const {spaceBand, spaceInterval} = event.extendedProps;
            if (spaceBand === "load" && spaceInterval.exclusive) return ["journal-space-busy"];
            return [`journal-space-${spaceBand}`];
          }
          if (event.extendedProps.manualLabel) return ["journal-manual-window", ...(event.extendedProps.closed ? ["is-closed"] : [])];
          if (event.extendedProps.selectedTime) return ["journal-selected-window"];
          if (event.extendedProps.working) return ["journal-working-hours"];
          if (event.extendedProps.windowStart && !event.extendedProps.personalWindow) return ["journal-free-window"];
          if (event.extendedProps.scheduleBreak) return ["journal-calendar-break"];
          if (event.display !== "pointer") return [
            ...(event.startEditable ? ["journal-movable"] : []),
            ...(event.extendedProps.withSpaceLoad ? ["journal-space-entry-with-load"] : [])
          ];
          if (spaces) return spaceOpenAt(this.data, String(event.resourceIds[0]), slotWallTime(event.start))
            ? ["journal-free-pointer"] : ["journal-hidden-pointer"];
          return (this.data.windowsMode ? this.data.editWindows && branchOpenAt(this.data, slotWallTime(event.start)) : freeWindowAt(this.data, event.resourceIds[0], slotWallTime(event.start)))
            ? ["journal-free-pointer"] : ["journal-hidden-pointer"];
        },
        displayEventTime: false,
        eventContent: ({event}) => {
          if (event.extendedProps.spaceBand) return spaceIntervalContent(event.extendedProps.spaceInterval);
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
          if (!spaces && event.extendedProps.personalWindow) {
            const button = document.createElement("button");
            button.type = "button";
            button.id = `journal-event-${event.id}`;
            button.className = "journal-personal-window-control";
            const starts = event.extendedProps.windowStart.slice(11, 16);
            const label = document.createElement("span");
            label.textContent = [starts + " +", event.extendedProps.room].filter(Boolean).join(" · ");
            button.append(label);
            button.setAttribute("aria-label", [t("Выбрать время"), starts, event.extendedProps.service, event.extendedProps.trainer, event.extendedProps.room].filter(Boolean).join(" "));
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
          if (spaces || data.view !== "list") return this.gridCard(event);
          return {domNodes: [listEntry(event.extendedProps)]};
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
          const props = event.extendedProps;
          const time = props.start.slice(11, 16) + (data.view === "list" ? "–" + props.end.slice(11, 16) : "");
          el.setAttribute("aria-label", [time, event.title, props.performer || props.trainer, props.room, props.label].filter(Boolean).join(" "));
          el.onkeydown = key => {
            if (key.target !== el || !["Enter", " "].includes(key.key)) return;
            key.preventDefault();
            this.openEvent(event.id);
          };
        },
        eventClick: ({event, jsEvent}) => {
          if (event.display !== "background" && !jsEvent.target.closest(".journal-preview-trigger")) this.openEvent(event.id);
        },
        eventDragStart: () => {
          this.preview.dragging = true;
          this.preview.close();
        },
        eventDragStop: () => {
          this.preview.dragging = false;
        },
        eventDrop: ({event, oldEvent, revert}) => {
          const resourceId = String(event.resourceIds[0]);
          const starts = slotWallTime(event.start);
          revert();
          if (starts === slotWallTime(oldEvent.start) && resourceId === String(oldEvent.resourceIds[0])) return;
          if (spaces && (!/^[1-9]\d*$/.test(resourceId) ||
              this.data.resources.find(resource => String(resource.id) === resourceId)?.extendedProps?.archived)) return;
          this.remember(`journal-event-${event.id}`);
          const target = spaces
            ? {space_id: resourceId, staff_id: String(event.extendedProps.performer_id)}
            : {staff_id: resourceId};
          this.pushEventTo("#journal-move-editor", "calendar-move", {id: event.id, starts, ...target});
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
      }
      if (this.columnWidth !== columnWidth) this.calendar.setOption("columnWidth", columnWidth);
      const focused = document.activeElement?.closest(".ec-event")?.id;
      this.calendar.setOption("events", calendarEvents);
      if (focused) requestAnimationFrame(() => {
        if (document.activeElement === document.body) document.getElementById(focused)?.focus({preventScroll:true});
      });
      if (data.savedWindow && previous.savedWindow?.token !== data.savedWindow.token) {
        this.calendar.setOption("scrollTime", data.savedWindow.time);
      }
    }
    if (data.view === "list" && !this.el.querySelector(".journal-list-heading")) {
      this.el.querySelector(".ec-list .ec-main")?.prepend(
        document.getElementById("journal-list-heading").content.cloneNode(true)
      );
    }
    this.hours = hours;
    this.signature = signature;
    this.color = color;
    this.mobile = mobile;
    this.columnWidth = columnWidth;
    this.gridResize.disconnect();
    cancelAnimationFrame(this.fitFrame);
    this.fitFrame = requestAnimationFrame(() => {
      for (const element of this.el.querySelectorAll(".ec-time-grid :is(.ec-main,.ec-header)")) {
        this.gridResize.observe(element);
      }
    });
    this.positionNow();
    this.el.classList.remove("work-client-failed");
    this.el.classList.add("journal-calendar-ready", "work-client-ready");
    this.el.setAttribute("data-ready", "");
  }
};
