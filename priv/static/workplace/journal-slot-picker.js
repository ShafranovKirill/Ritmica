import {t} from "./translations.js";
// EventCalendar exposes branch wall time through the local fields of its public Date.
export function slotWallTime(date) {
  const part = value => String(value).padStart(2, "0");
  return `${date.getFullYear()}-${part(date.getMonth()+1)}-${part(date.getDate())}T${part(date.getHours())}:${part(date.getMinutes())}:00`;
}

export function branchOpenAt(data, starts) {
  const hours = data.openingHours;
  const weekday = new Date(starts.slice(0, 10) + "T12:00:00Z").getUTCDay() || 7;
  const clock = starts.slice(11, 16);
  const day = hours[weekday];
  return day.enabled === "true" && day.from <= clock && clock < day.to;
}

export function freeWindowAt(data, staff, starts) {
  const minutes = Number(starts.slice(11, 13)) * 60 + Number(starts.slice(14, 16));
  if (minutes % data.step !== 0) return null;
  return data.windows.find(interval => !interval.extendedProps?.personalWindow && String(interval.resourceId) === String(staff) &&
    interval.start.slice(0, 19) <= starts && starts < interval.end.slice(0, 19));
}

const nonSlotTarget = ".ec-event:not(.ec-pointer), button, a, select, [popover]";

export class JournalSlotPicker {
  constructor(el, getData, getSlot, openEditor, signal) {
    this.el = el;
    this.getData = getData;
    this.openEditor = openEditor;
    el.addEventListener("pointerdown", event => {
      this.press = event.isPrimary && event.button === 0 && !event.target.closest(nonSlotTarget)
        ? {x: event.clientX, y: event.clientY} : null;
    }, {capture: true, signal});
    el.addEventListener("pointerup", event => {
      const press = this.press;
      if (!press || !this.getData().windowsMode || !this.getData().editWindows ||
          Math.abs(event.clientY - press.y) <= 5) return;
      this.press = null;
      const first = getSlot(press.x, press.y);
      const last = getSlot(event.clientX, event.clientY);
      if (!first?.resource || first.resource.id !== last?.resource?.id || first.allDay || last.allDay) return;
      const [start, end] = [first.date, last.date].sort((a, b) => a - b);
      if (slotWallTime(start).slice(0, 10) !== slotWallTime(end).slice(0, 10)) return;
      if (![start, end].every(date => branchOpenAt(this.getData(), slotWallTime(date)))) return;
      const finish = new Date(end);
      finish.setMinutes(finish.getMinutes() + this.getData().step);
      this.openEditor({starts: slotWallTime(start), finish: slotWallTime(finish),
        staff_id: String(first.resource.id), kind: "window"});
    }, {capture: true, signal});
    // Wait for the completed click. The gesture that opens the popover can also
    // dismiss it if it opens in EventCalendar's pointerup callback.
    el.addEventListener("click", event => {
      const press = this.press;
      this.press = null;
      if (!press || Math.hypot(event.clientX - press.x, event.clientY - press.y) > 5 ||
          event.target.closest(nonSlotTarget)) return;
      const slot = getSlot(event.clientX, event.clientY);
      if (slot?.resource && !slot.disabled && !slot.allDay && el.contains(slot.dayEl)) {
        this.showMenu(String(slot.resource.id), slotWallTime(slot.date), slot.dayEl, event);
      }
    }, {capture: true, signal});
  }

  close() {
    this.selection?.remove();
    this.selection = null;
    this.menuEvents?.abort();
    if (this.slotMenu?.matches(":popover-open")) this.slotMenu.hidePopover();
    this.slotMenu = null;
  }

  showMenu(staff, starts, anchor, point, choices = []) {
    if (this.getData().windowsMode) {
      if (this.getData().editWindows && branchOpenAt(this.getData(), starts)) this.openEditor({starts, staff_id: String(staff), kind: "window"});
      return;
    }
    const interval = freeWindowAt(this.getData(), staff, starts);
    if (!interval) return;
    this.close();

    const resource = this.getData().resources.find(item => String(item.id) === String(staff));
    const menu = this.el.closest("#work-journal").querySelector(".journal-slot-menu");
    if (!menu) return;
    this.menuEvents = new AbortController();
    const {signal} = this.menuEvents;
    menu.querySelector("[data-slot-staff]").textContent = resource.title;
    const time = menu.querySelector("#journal-slot-time");
    const label = menu.querySelector("[data-slot-time]");
    const multiple = choices.length > 1;
    time.closest(".work-field").hidden = !multiple;
    label.hidden = multiple;
    label.textContent = starts.slice(11, 16);
    const times = new Map(choices.map(value => [value.slice(11, 16), value]));
    const selectedTime = () => multiple ? times.get(time.querySelector("input:checked")?.value) : starts;
    if (multiple) {
      for (const input of time.querySelectorAll("input")) {
        input.disabled = !times.has(input.value);
        input.closest("[role=option]").parentElement.hidden = input.disabled;
        input.checked = input.value === starts.slice(11, 16);
      }
      time.dispatchEvent(new Event("change"));
    }
    for (const action of menu.querySelectorAll("[data-slot-action]")) {
      action.addEventListener("click", () => {
        const selected = selectedTime();
        if (!selected || !freeWindowAt(this.getData(), staff, selected)) return;
        menu.hidePopover();
        this.openEditor({starts: selected, staff_id: staff, kind: action.dataset.slotAction});
      }, {signal});
    }
    menu.querySelector(".ritmica-dialog-close").addEventListener("click", () => menu.hidePopover(), {signal});
    menu.addEventListener("toggle", event => {
      if (event.newState === "closed" && this.slotMenu === menu) this.close();
    }, {signal});
    const control = Array.from(this.el.querySelectorAll(".journal-window-control")).find(button =>
      button.dataset.staff === staff && button.dataset.start === interval.start);
    const band = control?.closest(".ec-bg-event");
    if (band) {
      const marker = document.createElement("div");
      marker.className = "journal-selected-slot";
      marker.setAttribute("aria-hidden", "true");
      const label = document.createElement("span");
      marker.append(label);
      const from = Date.parse(interval.start);
      const length = Date.parse(interval.end) - from;
      const paint = () => {
        const value = selectedTime() || starts;
        const offset = Date.parse(value + "Z") - from;
        marker.style.top = (100 * offset / length) + "%";
        marker.style.height = (100 * Math.min(this.getData().step * 60000, length - offset) / length) + "%";
        label.textContent = value.slice(11, 16) + " +";
      };
      paint();
      if (multiple) time.addEventListener("change", paint, {signal});
      band.append(marker);
      this.selection = marker;
    }
    this.slotMenu = menu;
    menu.showPopover({source: anchor});
    const rect = anchor.getBoundingClientRect();
    const x = point?.clientX ?? rect.left;
    const selected = this.selection?.getBoundingClientRect() ?? rect;
    const below = selected.bottom + 5;
    const y = below + menu.offsetHeight <= innerHeight - 8 ? below : selected.top - menu.offsetHeight - 5;
    menu.style.left = `${Math.max(8, Math.min(x, innerWidth - menu.offsetWidth - 8))}px`;
    menu.style.top = `${Math.max(8, Math.min(y, innerHeight - menu.offsetHeight - 8))}px`;
    (multiple ? time.querySelector("[role=combobox]") : menu.querySelector("[data-slot-action]")).focus({preventScroll: true});
  }

  windowControl(event) {
    const staff = String(event.resourceIds[0]);
    const start = event.extendedProps.windowStart;
    const end = event.extendedProps.windowEnd;
    // Snap to the same midnight-aligned grid as EventCalendar, including a shift
    // starting between two ticks or a window opening immediately after a visit.
    const dayStart = Date.parse(start.slice(0, 10) + "T00:00:00Z");
    const step = this.getData().step * 60000;
    const first = dayStart + Math.ceil((Date.parse(start) - dayStart) / step) * step;
    const choices = [];
    const limit = Date.parse(end);
    for (let tick = first; tick < limit; tick += step) {
      choices.push(new Date(tick).toISOString().slice(0, 19));
    }
    if (!choices.length) return {domNodes: []};
    const readonly = this.getData().windowsMode && !this.getData().editWindows;
    const button = document.createElement(readonly ? "span" : "button");
    if (!readonly) button.type = "button";
    button.id = `journal-slot-${staff}-${start}`;
    button.className = "journal-window-control";
    button.dataset.staff = staff;
    button.dataset.start = start;
    const person = this.getData().resources.find(item => String(item.id) === staff);
    const range = choices.length === 1 ? choices[0].slice(11,16) : choices[0].slice(11,16) + "–" + choices.at(-1).slice(11,16);
    button.textContent = `${readonly ? t("Начало") : t("Выбрать время")} ${person?.title ?? ""} ${start.slice(8,10)}.${start.slice(5,7)} ${range}`;
    if (readonly) return {domNodes: [button]};
    button.onclick = event => {
      event.stopPropagation();
      this.showMenu(staff, choices[0], button, null, choices);
    };
    return {domNodes: [button]};
  }
}
