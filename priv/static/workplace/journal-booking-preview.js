import {t} from "./translations.js";

export class JournalBookingPreview {
  constructor(el, pushEvent) {
    this.el = el;
    this.pushEvent = pushEvent;
  }

  button(event) {
    const button = document.getElementById("journal-preview-trigger").content.firstElementChild.cloneNode(true);
    const props = event.extendedProps;
    button.setAttribute("aria-label", [t("Детали записи"), props.start.slice(11, 16), props.customer || event.title].join(" · "));
    button.onpointerenter = e => {
      if (e.pointerType === "mouse" && !e.buttons && !this.pinned) this.show(button, event);
    };
    button.onpointerleave = () => this.scheduleClose();
    button.onpointerdown = button.onmousedown = button.onkeydown = e => e.stopPropagation();
    button.onclick = e => {
      e.stopPropagation();
      this.show(button, event, true);
    };
    return button;
  }

  onScroll(event) {
    if (this.panel && !this.panel.contains(event.target)) this.close();
  }

  close() {
    clearTimeout(this.timer);
    this.anchor?.setAttribute("aria-expanded", "false");
    this.panel?.remove();
    this.panel = this.anchor = null;
    this.pinned = false;
  }

  scheduleClose() {
    clearTimeout(this.timer);
    this.timer = setTimeout(() => {
      if (!this.pinned && !this.panel?.matches(":hover, :focus-within") && !this.anchor?.matches(":hover")) this.close();
    }, 220);
  }

  place() {
    const panel = this.panel;
    const rect = this.anchor.getBoundingClientRect();
    let x = rect.right + 4;
    let y = rect.top;
    if (x + panel.offsetWidth + 4 > innerWidth) {
      x = rect.left - panel.offsetWidth - 4;
      if (x < 4) {
        x = (innerWidth - panel.offsetWidth) / 2;
        y = rect.bottom + panel.offsetHeight + 8 <= innerHeight ? rect.bottom + 4 : rect.top - panel.offsetHeight - 4;
      }
    }
    panel.style.left = Math.max(4, Math.min(x, innerWidth - panel.offsetWidth - 4)) + "px";
    panel.style.top = Math.max(4, Math.min(y, innerHeight - panel.offsetHeight - 4)) + "px";
  }

  pin() {
    this.pinned = true;
    const actions = this.panel.querySelector(".booking-preview-statuses");
    actions.hidden = !actions.querySelector("[data-status]:not([hidden])");
    this.place();
    this.panel.focus({preventScroll: true});
  }

  show(anchor, event, pin = false) {
    if (this.dragging) return;
    clearTimeout(this.timer);
    if (this.anchor === anchor && this.panel.matches(":popover-open")) {
      if (pin) this.pin();
      return;
    }
    this.close();
    const id = String(event.id);
    const group = id.startsWith("group-");
    const props = event.extendedProps;
    const panel = document.getElementById("journal-booking-preview").content.firstElementChild.cloneNode(true);
    this.panel = panel;
    this.anchor = anchor;
    anchor.setAttribute("aria-expanded", "true");
    panel.tabIndex = -1;
    const field = name => panel.querySelector('[data-preview="' + name + '"]');
    const message = panel.querySelector(".booking-preview-message");
    const title = panel.querySelector("#journal-preview-title");
    title.textContent = group || props.personalWindow ? event.title : props.customer;
    if (!group && !props.personalWindow) field("service").textContent = props.service;
    field("time").textContent = props.start.slice(8, 10) + "." + props.start.slice(5, 7) + " · " +
      props.start.slice(11, 16) + "–" + props.end.slice(11, 16);
    field("performer").textContent = props.performer || props.trainer;
    const room = field("room");
    if (room) {
      room.parentElement.hidden = !props.room;
      room.textContent = props.room || "";
    }
    field("status").textContent = props.label;
    panel.onpointerenter = () => clearTimeout(this.timer);
    panel.onpointerleave = () => this.scheduleClose();
    panel.addEventListener("toggle", () => {
      if (!panel.matches(":popover-open") && this.panel === panel) this.close();
    });
    const remote = !props.reservation && !props.personalWindow;
    if (remote) message.textContent = t("Загрузка…");
    this.el.append(panel);
    panel.showPopover({source: anchor});
    if (pin) this.pin();
    else this.place();
    if (!remote) return;

    this.pushEvent("calendar-booking-details", {id}, details => {
      if (this.panel !== panel) return;
      message.textContent = details.ok ? "" : details.error || t("Не удалось загрузить запись.");
      if (details.ok) {
        field("status").textContent = details.label;
        if (group) {
          const roster = panel.querySelector(".booking-preview-group");
          roster.hidden = false;
          field("count").textContent = t("Записано") + " · " + details.booked + " / " + details.capacity;
          for (const person of details.participants) {
            const row = document.createElement("li");
            const status = document.createElement("span");
            status.textContent = person.label;
            row.append(person.name + (person.seats > 1 ? " × " + person.seats : ""), status);
            roster.querySelector("ul").append(row);
          }
        } else {
          title.textContent = details.customer;
          if (details.due != null) {
            field("due").parentElement.hidden = false;
            field("due").textContent = details.due;
          }
          this.bindActions(id, details);
        }
      }
      this.place();
    });
  }

  bindActions(id, details) {
    const panel = this.panel;
    const message = panel.querySelector(".booking-preview-message");
    const reason = panel.querySelector("form");
    const actions = panel.querySelector(".booking-preview-statuses");
    const options = [...actions.querySelectorAll("[data-status]")].filter(button =>
      details.allowed.includes(button.dataset.status) && details.status !== button.dataset.status);
    const save = status => {
      for (const option of options) option.disabled = true;
      reason.querySelector("button").disabled = true;
      message.textContent = t("Сохраняем…");
      this.pushEvent("calendar-booking-status", {
        id, status, revision: details.revision, key: details.key, reason: reason.elements.reason.value
      }, reply => {
        if (this.panel !== panel) return;
        if (reply.ok) {
          this.anchor.focus({preventScroll: true});
          this.close();
        }
        else {
          message.textContent = reply.error || t("Не удалось изменить статус.");
          reason.querySelector("button").disabled = false;
          for (const option of options) option.disabled = false;
          this.place();
        }
      });
    };
    for (const option of options) {
      option.hidden = false;
      option.onclick = () => {
        reason.hidden = option.dataset.status !== "no_show";
        if (reason.hidden) save(option.dataset.status);
        else { this.place(); reason.elements.reason.focus(); }
      };
    }
    actions.hidden = !this.pinned || !options.length;
    reason.onsubmit = e => { e.preventDefault(); save("no_show"); };
  }
}
