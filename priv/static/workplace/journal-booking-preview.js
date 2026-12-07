import {t} from "./translations.js";
function journalDuration(minutes) {
  const format = (value, unit) => new Intl.NumberFormat(document.documentElement.lang, {style: "unit", unit, unitDisplay: "long"}).format(value);
  return [minutes >= 60 && format(Math.floor(minutes / 60), "hour"),
    minutes % 60 > 0 && format(minutes % 60, "minute")].filter(Boolean).join(" ");
}


export class JournalBookingPreview {
  constructor(el, pushEvent) {
    this.el = el;
    this.pushEvent = pushEvent;
    this.dragging = false;
  }

  button(event) {
    const props = event.extendedProps;
    const clock = document.createElement("button");
    clock.type = "button";
    clock.className = "journal-booking-clock";
    clock.setAttribute("aria-label", t("Статус и детали записи на ") + props.start.slice(11, 16));
    clock.setAttribute("aria-haspopup", "dialog");
    clock.onpointerenter = e => {
      if (e.pointerType === "mouse" && e.buttons === 0) this.show(clock, event);
    };
    clock.onpointerleave = clock.onblur = () => this.scheduleClose(clock);
    clock.onpointerdown = clock.onmousedown = clock.onkeydown = e => e.stopPropagation();
    clock.onclick = e => { e.stopPropagation(); this.show(clock, event, true); };
    return clock;
  }

  onScroll(event) {
    if (this.panel && !this.panel.contains(event.target)) this.close();
  }

  close() {
    clearTimeout(this.timer);
    this.panel?.remove();
    this.panel = null;
  }

  scheduleClose(anchor) {
    clearTimeout(this.timer);
    this.timer = setTimeout(() => {
      const panel = this.panel;
      if (panel && !panel.matches(":hover, :focus-within") &&
          !anchor.matches(":hover, :focus") && !panel.querySelector("form:not([hidden])")) this.close();
    }, 220);
  }

  show(anchor, event, moveFocus = false) {
    if (this.dragging) return;
    clearTimeout(this.timer);
    const id = String(event.id);
    if (this.panel?.dataset.booking === id && this.panel.matches(":popover-open")) {
      if (moveFocus) this.panel.focus();
      return;
    }
    this.close();
    const props = event.extendedProps;
    const panel = document.getElementById("journal-booking-preview").content.firstElementChild.cloneNode(true);
    this.panel = panel;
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
    panel.onpointerenter = () => clearTimeout(this.timer);
    panel.onpointerleave = panel.onfocusout = () => this.scheduleClose(anchor);
    panel.addEventListener("toggle", () => {
      if (!panel.matches(":popover-open") && this.panel === panel) this.close();
    });
    this.el.append(panel);
    panel.showPopover({source: anchor});

    const place = () => {
      const rect = anchor.getBoundingClientRect();
      let x = rect.right + panel.offsetWidth + 6 <= innerWidth ? rect.right + 3 : rect.left - panel.offsetWidth - 3;
      panel.style.left = Math.max(4, Math.min(x, innerWidth - panel.offsetWidth - 4)) + "px";
      panel.style.top = Math.max(4, Math.min(rect.top, innerHeight - panel.offsetHeight - 4)) + "px";
    };
    place();
    if (moveFocus) panel.focus();

    this.pushEvent("calendar-booking-details", {id}, details => {
      if (this.panel !== panel) return;
      if (!details.ok) {
        message.textContent = details.error || t("Не удалось загрузить запись.");
        return;
      }
      message.textContent = "";
      panel.querySelector(".booking-preview-time").textContent = time + " · " + journalDuration(details.durationMinutes);
      for (const row of panel.querySelectorAll("[data-money]")) {
        const amount = details[row.dataset.money];
        row.hidden = false;
        row.querySelector("dd").textContent = amount ?? t("Нет данных");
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
        message.textContent = t("Сохраняем…");
        this.pushEvent("calendar-booking-status", {
          id, status, revision: details.revision, key: details.key, reason: reason.elements.reason.value
        }, reply => {
          if (this.panel !== panel) return;
          if (reply.ok) this.close();
          else {
            message.textContent = reply.error || t("Не удалось изменить статус.");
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
  }
}
