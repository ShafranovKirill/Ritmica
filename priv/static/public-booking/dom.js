import {positionMenu} from "../workplace/select-menu.js";

// The public booking page renders the same SaladUI controls without a LiveView socket.
export function bindSelect(field, onSelect) {
  const control = field.querySelector(".work-filter-select");
  const trigger = control.querySelector("[role=combobox]");
  const list = control.querySelector("[role=listbox]");
  list.popover = "auto";
  list.addEventListener("toggle", () => {
    const shown = list.matches(":popover-open");
    control.dataset.state = shown ? "open" : "closed";
    trigger.setAttribute("aria-expanded", String(shown));
  });
  function open(value) {
    control.dataset.state = value ? "open" : "closed";
    trigger.setAttribute("aria-expanded", String(value));
    if (value) {
      list.showPopover();
      positionMenu(trigger, list, field.hasAttribute("data-booking-language") ? 168 : 0);
      list.querySelector("input:checked")?.focus({preventScroll:true});
    } else if (list.matches(":popover-open")) {
      list.hidePopover();
    }
  }
  function sync(value) {
    for (const option of list.querySelectorAll("[role=option]")) {
      const input = option.querySelector("input");
      input.checked = input.value === value;
      option.setAttribute("aria-selected", String(input.checked));
      if (input.checked) trigger.querySelector(".select-value").dataset.content = option.dataset.filterSelectOption;
    }
  }
  trigger.addEventListener("click", () => open(control.dataset.state !== "open"));
  control.addEventListener("keydown", event => {
    if (event.key === "ArrowDown" && event.target === trigger) {
      event.preventDefault();
      open(true);
    } else if ((event.key === "Escape" || event.key === "Tab") && control.dataset.state === "open") {
      if (event.key === "Escape") event.preventDefault();
      open(false);
      trigger.focus();
    } else if (event.key === "Enter" && event.target.matches("input")) {
      event.preventDefault();
      event.target.click();
    }
  });
  list.addEventListener("click", event => {
    const option = event.target.closest("[role=option]");
    if (!option) return;
    if (!event.target.matches("input")) event.preventDefault();
    const value = option.dataset.value;
    sync(value);
    open(false);
    trigger.focus();
    onSelect(value);
  });
  list.addEventListener("change", event => {
    // Arrow keys can change a radio without generating a click.
    if (control.dataset.state === "open") {
      sync(event.target.value);
      open(false);
      trigger.focus();
      onSelect(event.target.value);
    }
  });
  return sync;
}
export function node(tag, attrs = {}, children = []) {
  const element = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs)) {
    if (value !== null && value !== undefined && value !== false) {
      element.setAttribute(key, value === true ? "" : value);
    }
  }
  for (const child of children.flat(Infinity)) {
    if (child !== null && child !== undefined && child !== false) element.append(child);
  }
  return element;
}

export function action(text, run, attrs = {}) {
  const button = node("button", {type: "button", class: "booking-button", ...attrs}, [text]);
  button.addEventListener("click", run);
  return button;
}

const iconPaths = {
  copy: "M9 11a2 2 0 0 1 2-2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-8a2 2 0 0 1-2-2zM15 6V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h1",
  close: "m6 6 12 12M6 18 18 6",
  globe: "M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0ZM2 12h20M12 2c-5.5 5.5-5.5 14.5 0 20 5.5-5.5 5.5-14.5 0-20Z",
  sunrise: "M3 18h18M6 21h12M6 15a6 6 0 0 1 12 0M12 3v3M4 7l2 2m14-2-2 2M2 14h1m18 0h1",
  sun: "M17 12a5 5 0 1 1-10 0 5 5 0 0 1 10 0M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5",
  moon: "M21 13A9 9 0 0 1 11 3a9 9 0 1 0 10 10Z",
  person: "M20 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2M12 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8Z",
  service: "M5 6h14M5 12h14M5 18h9",
  calendar: "M7 3v4m10-4v4M3 10h18M5 5h14a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2Z",
  phone: "M4 3h4l2 5-3 2c1 3 4 6 7 7l2-3 5 2v4c0 3-8 1-13-4S1 3 4 3Z",
  pin: "M20 10c0 6-8 11-8 11S4 16 4 10a8 8 0 1 1 16 0ZM12 13a3 3 0 1 0 0-6 3 3 0 0 0 0 6Z",
  info: "M12 11v5m0-8v.1M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0Z",
  next: "m9 6 6 6-6 6",
  previous: "m15 6-6 6 6 6",
  check: "m5 12 4 4L19 6"
};

export function icon(name) {
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  const path = document.createElementNS(svg.namespaceURI, "path");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("aria-hidden", "true");
  svg.classList.add("booking-icon");
  path.setAttribute("d", iconPaths[name]);
  svg.append(path);
  return svg;
}

export function choice(text, detail, symbol, run, attrs = {}) {
  const button = action("", run, {class: "booking-choice", ...attrs});
  button.append(node("span", {class: "booking-choice-icon", "data-symbol": symbol}, [icon(symbol)]),
    node("span", {class: "booking-choice-copy"}, [node("strong", {}, [text]), detail && node("small", {}, [detail])]),
    button.classList.contains("booking-path") ? "" : icon("next"));
  return button;
}

export function checkbox(label, value, update, required = false) {
  const field = node("input", {type: "checkbox", checked: value, required});
  field.addEventListener("change", () => update(field.checked));
  return node("label", {class: "booking-check"}, [field, label]);
}
