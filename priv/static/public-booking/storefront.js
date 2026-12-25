import {catalogList} from "./catalog.js";
import {node, action, icon} from "./dom.js";
import {galleryArrows, galleryKeys, gallerySwipe, photoCarousel} from "./store-gallery.js";
import {confirmedPoint, locationMap, mapSnapshot} from "./store-location-map.js";

const quiet = {class: "booking-button booking-quiet"};
const mapAction = {class: quiet.class + " store-map-action"};
const image = src => node("img", {src, alt: "", draggable: "false", loading: "lazy", decoding: "async"});
const muted = text => text && node("span", {class: "booking-muted"}, [text]);
const externalLink = (href, attrs, children) =>
  node("a", {href, target: "_blank", rel: "noopener noreferrer", ...attrs}, children);

function clipboard(value, t) {
  const status = node("span", {role: "status"});
  let timeout;
  return {status, copy: async () => {
    try {
      await navigator.clipboard.writeText(value);
      status.textContent = t("Скопировано");
    } catch { status.textContent = t("Не удалось скопировать"); }
    clearTimeout(timeout);
    timeout = setTimeout(() => { status.textContent = ""; }, 2500);
  }};
}

function phoneContact(phone, t) {
  const {status, copy} = clipboard(phone.textContent, t);
  const number = phone.textContent.replace(/^\+7(\d{3})(\d{3})(\d{2})(\d{2})$/, "+7 $1 $2-$3-$4");
  const dial = matchMedia("(hover: none) and (pointer: coarse)").matches;
  const label = t(dial ? "Позвонить" : "Скопировать номер") + " " + number;
  const attrs = {...quiet, "aria-label": label, title: label};
  const content = [icon("phone"), node("span", {}, [number])];
  const control = dial ? node("a", {href: phone.href, ...attrs}, content) : action(content, copy, attrs);
  return node("div", {class: "store-contact store-copy-action"}, [control, status]);
}

function locationPhotos(branch, purpose) {
  const source = document.getElementById("booking-about-location-" + branch.id);
  return Array.from(source?.querySelectorAll('img[data-location-photo="' + purpose + '"][src]') || []);
}

function locationCard(branch, yandex, t) {
  if (!branch.address) return null;
  const address = node("h3", {}, [branch.address]);
  const directions = branch.directions?.trim() || branch.landmarks?.trim();
  const photos = locationPhotos(branch, "directions");
  const route = (directions || photos.length > 0) &&
    document.getElementById("booking-contact-disclosure").content.firstElementChild.cloneNode(true);
  if (route) {
    route.querySelector("[data-contact-title]").textContent = t("Как пройти");
    const body = route.querySelector("[data-contact-methods]");
    if (directions) body.append(muted(directions));
    if (photos.length) {
      body.append(node("div", {class: "store-route-photos"}, photos.map(photo => photo.cloneNode(true))));
    }
  }

  const point = branch.map_point;
  const confirmed = confirmedPoint(point);
  const open = event => map.open(event.currentTarget);
  const snapshot = confirmed && /^\/(?![/\\])/.test(branch.map_preview_url || "") ? branch.map_preview_url : null;
  const label = text => node("span", {}, [t(text)]);
  const openMap = confirmed && action([icon("map"), label("Открыть карту")], open,
    {...mapAction, "aria-haspopup": "dialog"});
  const hasYandex = yandex?.startsWith("https://");
  const externalMap = hasYandex
    ? externalLink(yandex, mapAction, [
      node("span", {class: "store-yandex-symbol"}, [icon("yandex")]), label("Открыть в Яндекс")
    ])
    : branch.map_url?.startsWith("https://") && externalLink(branch.map_url, mapAction, [
      icon("map"), label(openMap ? "Открыть внешнюю карту" : "Открыть карту")
    ]);
  const preview = snapshot ? mapSnapshot(snapshot, t, open) : null;
  const dialogLink = confirmed && (hasYandex
    ? externalLink(yandex, mapAction, [icon("yandexMaps"), label("Открыть в Яндекс Картах")])
    : externalMap && externalMap.cloneNode(true));
  const map = confirmed && locationMap({point, address: branch.address, snapshot, externalMap: dialogLink, t});
  const actions = (openMap || externalMap) && node("div", {class: "store-address-actions"}, [openMap, externalMap]);
  const element = node("section", {class: "store-section store-address", "aria-label": t("Адрес")}, [
    node("div", {class: "store-heading"}, [
      address,
      route
    ]),
    (preview || actions) && node("div", {class: "store-address-map"}, [preview?.element, actions])
  ]);
  return {element, mount: (signal, observe) => {
    if (route) {
      // Keep a single address and disclosure, including when the viewport changes.
      const mobile = matchMedia("(width < 768px)");
      const trigger = route.querySelector("summary");
      const placeAddress = () => {
        if (mobile.matches) trigger.prepend(address);
        else route.before(address);
      };
      mobile.addEventListener("change", placeAddress, {signal});
      placeAddress();
    }
    if (preview) {
      preview.mount(signal, () => openMap.focus());
      const {element: snapshot} = preview;
      const pin = snapshot.querySelector(".store-geo-pin svg");
      const alignPin = () => {
        const {height, bottom} = snapshot.getBoundingClientRect();
        if (!height) return;
        const actionTop = actions.getBoundingClientRect().top;
        const lift = (bottom - actionTop - pin.getBoundingClientRect().height) / 2;
        snapshot.style.setProperty("--map-preview-lift", lift + "px");
      };
      for (const target of [snapshot, actions, pin]) observe(target, alignPin);
      alignPin();
    }
    map && map.mount(element, signal);
  }};
}

// Only extract text from editor documents. No arbitrary markup or links in card buttons.
function plain(value) {
  if (!value?.startsWith("tiptap:")) return value;
  const read = part => part.text || (part.content || []).map(read).join(part.type === "paragraph" ? "" : " ");
  try { return read(JSON.parse(value.slice(7))).trim(); } catch { return ""; }
}

export function conditions({prices, min_minutes: min, max_minutes: max}, locale, t) {
  const amounts = prices.map(({kind, currency, price_minor}) => {
    if (kind === "unknown") return t("Цена по запросу");
    if (kind === "free") return t("Бесплатно");
    return (kind === "from" ? t("от ") : "") + new Intl.NumberFormat(locale,
      {style: "currency", currency, minimumFractionDigits: 0}).format(price_minor / 100);
  });
  return amounts.join(" / ") + " · " + (min === max ? min : min + "–" + max) + t(" мин");
}

export function viewer(works, index, trigger, t, label = "Примеры работ", {booking, fullScreen = false} = {}) {
  const title = node("h2", {id: fullScreen ? "location-photo-title" : "work-title", "aria-live": "polite"});
  const photo = node("img", {alt: "", draggable: "false", decoding: "async"});
  const close = action(icon("close"), () => dialog.close(), {...quiet, autofocus: true, "aria-label": t("Закрыть")});
  const details = node("div", {class: "store-viewer-details", "aria-live": "polite"});
  const multiple = works.length > 1;
  const arrows = fullScreen && multiple && galleryArrows({previousLabel: t("Назад"), nextLabel: t("Вперёд"), move});
  function show() {
    title.textContent = t(label) + " " + (index + 1) + " / " + works.length;
    photo.src = works[index].data;
    if (arrows) arrows.update(index, works.length);
    const item = works[index].service;
    if (item && booking) {
      details.replaceChildren(node("strong", {}, [item.name]),
        node("p", {}, [conditions(item.conditions, booking.locale, t)]),
        action(t("Записаться"), () => {
          dialog.close();
          booking.select(item);
        }, {class: "booking-button booking-primary"}));
    } else details.replaceChildren();
  }
  function move(delta) {
    const next = index + delta;
    if (fullScreen && (next < 0 || next >= works.length)) return;
    index = (next + works.length) % works.length;
    show();
  }
  const frame = node("div", {class: "store-frame"}, [
    photo,
    arrows ? arrows.elements : multiple && [
      action(icon("previous"), () => move(-1), {...quiet, "aria-label": t("Назад")}),
      action(icon("next"), () => move(1), {...quiet, "aria-label": t("Вперёд")})
    ]
  ]);
  const dialog = node("dialog", {
    class: "booking-dialog store-viewer" + (fullScreen ? " store-location-viewer" : ""),
    "aria-labelledby": title.id
  }, [
    node("div", {class: "booking-dialog-heading"}, [title, close]),
    frame,
    details
  ]);
  if (multiple) {
    galleryKeys(dialog, move);
    if (fullScreen) gallerySwipe(frame, move);
  }
  dialog.onclose = () => {
    dialog.remove();
    if (fullScreen || document.activeElement === document.body) trigger.focus({preventScroll: true});
  };
  trigger.closest(".booking-stage").append(dialog);
  show();
  dialog.showModal();
}

export function storefront({data, config, master, phone, staffPhoto, open, viewWork, fetchPage, loading,
  t, locale, state, save, book, choose}) {
  const {branch, catalog, performers, works} = data;
  const theme = config.content.theme;
  let name = master?.name || theme.name?.trim() || branch.name;
  const mounts = [];
  const refresh = new Map();
  if (data.card?.phone?.startsWith("tel:")) {
    phone = {href: data.card.phone, textContent: data.card.phone.slice(4)};
  }
  const description = plain(data.master_description || branch.description || theme.description);
  const bio = node("div", {class: "store-bio"}, [description]);
  const expand = action(t("Развернуть"), () => {
    const open = bio.classList.toggle("expanded");
    expand.setAttribute("aria-expanded", String(open));
    expand.textContent = t(open ? "Свернуть" : "Развернуть");
  }, {...quiet, hidden: true, "aria-expanded": "false"});
  const links = data.card?.links || {};
  const socials = [["instagram", "Instagram"], ["vk", "VK"], ["telegram", "Telegram"]]
    .filter(([key]) => links[key]?.startsWith("https://"))
    .map(([key, label]) => externalLink(links[key], {...quiet, "aria-label": label, title: label}, [icon(key)]));
  function hero() {
    const photos = locationPhotos(branch, "gallery").map(img => ({data: img.getAttribute("src")}));
    const label = t("Фото локации");
    const gallery = photoCarousel({
      photos, label, openLabel: t("Открыть фото локации"),
      previousLabel: label + " · " + t("Назад"),
      nextLabel: label + " · " + t("Вперёд"),
      onOpen: (index, trigger) => viewer(photos, index, trigger, t, "Фото локации", {fullScreen: true})
    });
    const portrait = master?.photo_available && staffPhoto(master.id, "store-identity-portrait");
    const logo = data.card?.logo && image(data.card.logo);
    if (logo && !data.card.has_location_logo) logo.classList.add("store-identity-company-logo");
    const avatar = node("span", {class: "store-identity-avatar", "aria-hidden": "true"}, [
      icon(master ? "person" : "pin"), logo, portrait
    ]);
    if (portrait && logo && data.card.has_location_logo) {
      // Older main images could be photos of the room. A square location portrait takes precedence.
      const useLocationPortrait = () => {
        if (logo.naturalWidth && logo.naturalWidth === logo.naturalHeight) avatar.append(logo);
      };
      logo.addEventListener("load", useLocationPortrait, {once: true});
      if (logo.complete) useLocationPortrait();
    }
    return node("div", {class: "store-info store-hero"}, [
      gallery,
      node("div", {class: "store-copy"}, [
        node("div", {class: "store-identity"}, [
          avatar,
          node("div", {class: "store-identity-text"}, [master && muted(master.specialization)])
        ]),
        description && [bio, expand],
        (phone || socials.length > 0) && node("div", {class: "store-contacts"}, [
          phone && phoneContact(phone, t),
          socials.length > 0 && node("div", {class: "store-socials"}, socials)
        ])
      ])
    ]);
  }

  function rail(key, label, count, cards) {
    if (!cards.length) return null;
    const track = node("div", {class: "store-track store-" + key}, cards);
    const arrow = (delta, symbol, text) => action(icon(symbol), () => {
      track.scrollBy({left: delta * (cards[1].offsetLeft - cards[0].offsetLeft)});
    }, {"aria-label": label + " · " + t(text)});
    const prev = arrow(-1, "previous", "Назад");
    const next = arrow(1, "next", "Вперёд");
    const arrows = node("div", {class: "store-arrows", hidden: true}, [prev, next]);
    const update = () => {
      const end = track.scrollWidth - track.clientWidth;
      arrows.hidden = end <= 1 || cards.length < 2;
      prev.disabled = track.scrollLeft < 1;
      next.disabled = track.scrollLeft >= end - 1;
    };
    track.onscroll = update;
    track.addEventListener("focusin", event => {
      const card = event.target.closest(".store-card");
      const bounds = card.getBoundingClientRect();
      const area = track.getBoundingClientRect();
      if (bounds.left < area.left || bounds.right > area.right) track.scrollLeft += bounds.left - area.left;
    });
    mounts.push(observer => {
      observer.observe(track);
      track.scrollLeft = state[key] || 0;
      track.addEventListener("scrollend", () => {
        if (!track.isConnected) return;
        state[key] = track.scrollLeft;
        save();
      });
      update();
    });
    refresh.set(track, update);
    return node("section", {class: "store-section"}, [
      node("div", {class: "store-heading"}, [node("h3", {}, [label, " ", muted(count)]),
        key !== "staff" && action([t("Смотреть все"), icon("next")], () => open(key === "services" ? "catalog" : "gallery"),
          {...quiet, "data-all": key}), arrows]), track
    ]);
  }

  const labels = config.content.terminology || {};
  const services = t(labels.services || "Услуги");
  const staff = t(labels.performers || "Специалисты");
  const examples = t("Примеры работ");
  const primary = {class: "booking-button booking-primary"};
  const unavailable = () => muted(t("Запись недоступна"));
  const {service, profile} = data;
  function card(kind, item, content, details, select) {
    return node("article", {class: "store-card"}, [
      action(content, details, {class: "booking-button store-details", "data-item": kind + ":" + item.id}),
      item.bookable === false ? unavailable() : action(t("Записаться"), select,
        {...primary, "aria-label": t("Записаться") + " · " + item.name})
    ]);
  }
  const serviceCard = item => card("service", item, [item.gallery[0] && image(item.gallery[0].data),
    node("span", {}, [muted(t(item.category.name)), node("strong", {}, [item.name]), conditions(item.conditions, locale, t)])
  ], () => open("service", item), () => book(item));
  const personCard = item => card("performer", item, [
    item.photo_available ? staffPhoto(item.id, "store-portrait") :
      node("span", {class: "store-initial", "aria-hidden": "true"}, [item.name.slice(0, 1)]),
    node("span", {}, [node("strong", {}, [item.name]), muted(plain(item.public_description)),
      item.conditions && conditions(item.conditions, locale, t)])
  ], () => open("profile", service, item), () => service ? book(service, item) : choose(item.id));
  const photos = works.map((work, index) =>
    action([image(work.thumb || work.data), work.service && node("span", {}, [work.service.name])], event => viewWork(work, event.currentTarget),
      {class: "booking-button store-card store-details store-work", "aria-label": examples + " " + (index + 1) + (work.service ? " · " + work.service.name : "")}));
  const workRail = () => rail("works", examples, works.length, photos);
  const serviceRail = () => rail("services", services, catalog.total, catalog.items.map(serviceCard));
  let elements, location;
  if (state.view === "catalog") {
    name = [services + " " + catalog.total, profile?.name].filter(Boolean).join(" · ");
    elements = catalogList({catalog, state, save, t, serviceCard, fetchPage, loading});
  } else if (state.view === "gallery") {
    name = [examples + " " + works.length, profile?.name].filter(Boolean).join(" · ");
    elements = [node("div", {class: "store-grid"}, photos)];
  } else if (state.view === "profile" || state.view === "service") {
    const isProfile = state.view === "profile";
    const item = isProfile ? profile : service;
    name = item.name;
    const pictures = isProfile ? item.photo_available && staffPhoto(item.id, "store-portrait") :
      item.gallery.length && node("div", {class: "store-track detail-photos"}, item.gallery.map((photo, index) =>
        action(image(photo.data), event => viewer(item.gallery, index, event.currentTarget, t, item.name),
          {class: "booking-button store-details", "aria-label": item.name + " " + (index + 1)})));
    const copy = node("div", {class: "store-copy"}, [
      muted(isProfile ? branch.name : t(item.category.name)),
      item.public_description && node("div", {}, [plain(item.public_description)]),
      service && isProfile && action([service.name, icon("next")], () => open("service", service), quiet),
      service && node("strong", {}, [conditions(service.conditions, locale, t)]),
      item.bookable === false ? unavailable() : action(t("Записаться"),
        () => service ? book(service) : choose(profile.id), primary),
      profile && !config.locked?.performer_id && action([icon("previous"), t("К локации")], () => open(null), quiet)
    ]);
    elements = [node("div", {class: "store-info store-detail"}, [pictures || null, copy]),
      isProfile ? [workRail(), serviceRail()] : !master && performers.length &&
        node("section", {class: "store-section"}, [
          node("div", {class: "store-heading"}, [node("h3", {}, [staff + " " + performers.length])]),
          node("div", {class: "store-staff detail-staff"}, performers.map(personCard))
        ])];
  } else {
    location = locationCard(branch, links.yandex, t);
    elements = [hero(), location?.element,
    !master && rail("staff", staff, performers.length, performers.map(personCard)),
    serviceRail(), workRail(),
    config.content.consents.some(row => row.required) && node("footer", {class: "store-section"}, [
      config.content.consents.filter(row => row.required).map(row => row.url?.startsWith("https://")
        ? node("a", {class: "booking-text-link", href: row.url, target: "_blank", rel: "noopener"}, [row.text || t("Условия")])
        : node("p", {}, [row.text || t("Условия")]))
    ])
    ];
  }
  function mount(stage, signal) {
    const heading = stage.querySelector("h2");
    // Moving the heading drops focus. Preserve show()'s decision for editor previews.
    const refocus = document.activeElement === heading;
    stage.querySelector(".store-identity-text, .store-detail .store-copy")?.prepend(heading);
    if (refocus) heading.focus({preventScroll: true});
    const observer = new ResizeObserver(entries => {
      if (!heading.isConnected) return observer.disconnect();
      for (const {target} of entries) {
        if (target === bio && !bio.classList.contains("expanded")) expand.hidden = bio.scrollHeight <= bio.clientHeight + 1;
        else refresh.get(target)?.();
      }
    });
    signal.addEventListener("abort", () => observer.disconnect(), {once: true});
    if (bio.isConnected) observer.observe(bio);
    mounts.forEach(start => start(observer));
    for (const img of stage.querySelectorAll("img")) {
      img.draggable = false;
      img.onerror = () => { img.hidden = true; };
      if (img.complete && !img.naturalWidth) img.hidden = true;
    }
    stage.querySelector(".booking-stage").addEventListener("dragstart", event => {
      if (event.target instanceof HTMLImageElement) event.preventDefault();
    }, {signal});
    location?.mount(signal, (target, update) => {
      refresh.set(target, update);
      observer.observe(target);
    });
  }
  return {name, elements, mount};
}
