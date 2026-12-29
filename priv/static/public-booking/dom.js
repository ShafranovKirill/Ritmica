import {positionMenu} from "../workplace/select-menu.js";

export function template(id) {
  return document.getElementById(id).content.firstElementChild.cloneNode(true);
}

function skeleton(type, label) {
  const block = template("booking-loading-" + type);
  block.querySelector("[data-skeleton-label]").textContent = label;
  return block;
}

export const loading = {
  services: t => skeleton("list", t("Загружаем услуги…")),
  schedule: t => skeleton("calendar", t("Загружаем расписание…")),
  history: t => skeleton("list", t("Загружаем записи…")),
  times: t => skeleton("list", t("Загружаем время…"))
};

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
  map: "m3 6 6-3 6 3 6-3v15l-6 3-6-3-6 3ZM9 3v15m6-12v15",
  route: "M8 5a2 2 0 1 1-4 0 2 2 0 0 1 4 0Zm12 14a2 2 0 1 1-4 0 2 2 0 0 1 4 0ZM8 5h8a3.5 3.5 0 0 1 0 7H8a3.5 3.5 0 0 0 0 7h8",
  info: "M12 11v5m0-8v.1M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0Z",
  next: "m9 6 6 6-6 6",
  previous: "m15 6-6 6 6 6",
  check: "m5 12 4 4L19 6"
};

// Font Awesome Free 6.7.2 by Fonticons, Inc. — https://fontawesome.com/license/free (CC BY 4.0)
const brands = {
  instagram: [448, 512, "M224.1 141c-63.6 0-114.9 51.3-114.9 114.9s51.3 114.9 114.9 114.9S339 319.5 339 255.9 287.7 141 224.1 141zm0 189.6c-41.1 0-74.7-33.5-74.7-74.7s33.5-74.7 74.7-74.7 74.7 33.5 74.7 74.7-33.6 74.7-74.7 74.7zm146.4-194.3c0 14.9-12 26.8-26.8 26.8-14.9 0-26.8-12-26.8-26.8s12-26.8 26.8-26.8 26.8 12 26.8 26.8zm76.1 27.2c-1.7-35.9-9.9-67.7-36.2-93.9-26.2-26.2-58-34.4-93.9-36.2-37-2.1-147.9-2.1-184.9 0-35.8 1.7-67.6 9.9-93.9 36.1s-34.4 58-36.2 93.9c-2.1 37-2.1 147.9 0 184.9 1.7 35.9 9.9 67.7 36.2 93.9s58 34.4 93.9 36.2c37 2.1 147.9 2.1 184.9 0 35.9-1.7 67.7-9.9 93.9-36.2 26.2-26.2 34.4-58 36.2-93.9 2.1-37 2.1-147.8 0-184.8zM398.8 388c-7.8 19.6-22.9 34.7-42.6 42.6-29.5 11.7-99.5 9-132.1 9s-102.7 2.6-132.1-9c-19.6-7.8-34.7-22.9-42.6-42.6-11.7-29.5-9-99.5-9-132.1s-2.6-102.7 9-132.1c7.8-19.6 22.9-34.7 42.6-42.6 29.5-11.7 99.5-9 132.1-9s102.7-2.6 132.1 9c19.6 7.8 34.7 22.9 42.6 42.6 11.7 29.5 9 99.5 9 132.1s2.7 102.7-9 132.1z"],
  vk: [448, 512, "M31.4907 63.4907C0 94.9813 0 145.671 0 247.04V264.96C0 366.329 0 417.019 31.4907 448.509C62.9813 480 113.671 480 215.04 480H232.96C334.329 480 385.019 480 416.509 448.509C448 417.019 448 366.329 448 264.96V247.04C448 145.671 448 94.9813 416.509 63.4907C385.019 32 334.329 32 232.96 32H215.04C113.671 32 62.9813 32 31.4907 63.4907ZM75.6 168.267H126.747C128.427 253.76 166.133 289.973 196 297.44V168.267H244.16V242C273.653 238.827 304.64 205.227 315.093 168.267H363.253C359.313 187.435 351.46 205.583 340.186 221.579C328.913 237.574 314.461 251.071 297.733 261.227C316.41 270.499 332.907 283.63 346.132 299.751C359.357 315.873 369.01 334.618 374.453 354.747H321.44C316.555 337.262 306.614 321.61 292.865 309.754C279.117 297.899 262.173 290.368 244.16 288.107V354.747H238.373C136.267 354.747 78.0267 284.747 75.6 168.267Z"],
  telegram: [496, 512, "M248,8C111.033,8,0,119.033,0,256S111.033,504,248,504,496,392.967,496,256,384.967,8,248,8ZM362.952,176.66c-3.732,39.215-19.881,134.378-28.1,178.3-3.476,18.584-10.322,24.816-16.948,25.425-14.4,1.326-25.338-9.517-39.287-18.661-21.827-14.308-34.158-23.215-55.346-37.177-24.485-16.135-8.612-25,5.342-39.5,3.652-3.793,67.107-61.51,68.335-66.746.153-.655.3-3.1-1.154-4.384s-3.59-.849-5.135-.5q-3.283.746-104.608,69.142-14.845,10.194-26.894,9.934c-8.855-.191-25.888-5.006-38.551-9.123-15.531-5.048-27.875-7.717-26.8-16.291q.84-6.7,18.45-13.7,108.446-47.248,144.628-62.3c68.872-28.647,83.183-33.623,92.511-33.789,2.052-.034,6.639.474,9.61,2.885a10.452,10.452,0,0,1,3.53,6.716A43.765,43.765,0,0,1,362.952,176.66Z"],
  yandex: [256, 512, "M153.1 315.8L65.7 512H2l96-209.8c-45.1-22.9-75.2-64.4-75.2-141.1C22.7 53.7 90.8 0 171.7 0H254v512h-55.1V315.8h-45.8zm45.8-269.3h-29.4c-44.4 0-87.4 29.4-87.4 114.6 0 82.3 39.4 108.8 87.4 108.8h29.4V46.5z"],
  // Яндекс Карты — https://yandex.ru/maps/favicon.svg
  yandexMaps: [16, 16, [
    ["M8 1C4.6862 1 2 3.6862 2 7C2 8.6563 2.6711 10.156 3.7565 11.2417C4.8422 12.328 7.4 13.9 7.55 15.55C7.57249 15.7974 7.7516 16 8 16C8.2484 16 8.42751 15.7974 8.45 15.55C8.6 13.9 11.1578 12.328 12.2435 11.2417C13.3289 10.156 14 8.6563 14 7C14 3.6862 11.3138 1 8 1Z", "#FF4433"],
    ["M8.00002 9.10015C9.15982 9.10015 10.1 8.15994 10.1 7.00015C10.1 5.84035 9.15982 4.90015 8.00002 4.90015C6.84023 4.90015 5.90002 5.84035 5.90002 7.00015C5.90002 8.15994 6.84023 9.10015 8.00002 9.10015Z", "#fff"]
  ]]
};

export function icon(name) {
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  const [width, height, data] = brands[name] || [24, 24, iconPaths[name]];
  svg.setAttribute("viewBox", "0 0 " + width + " " + height);
  svg.setAttribute("aria-hidden", "true");
  svg.classList.add("booking-icon");
  for (const [shape, fill] of Array.isArray(data) ? data : [[data]]) {
    const path = document.createElementNS(svg.namespaceURI, "path");
    path.setAttribute("d", shape);
    if (fill) {
      path.setAttribute("fill", fill);
      path.setAttribute("stroke", "none");
    }
    svg.append(path);
  }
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
