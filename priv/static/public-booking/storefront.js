import {node, action, icon} from "./dom.js";
import {showPoint} from "./map.js";

const quiet = {class: "booking-button booking-quiet"};
const image = src => node("img", {src, alt: "", loading: "lazy", decoding: "async"});
const muted = text => text && node("span", {class: "booking-muted"}, [text]);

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

export function viewer(works, index, trigger, t) {
  const title = node("h2", {id: "work-title", "aria-live": "polite"});
  const photo = image(works[index].data);
  const close = action(t("Закрыть"), () => dialog.close(), {autofocus: true});
  const move = delta => {
    index = (index + delta + works.length) % works.length;
    title.textContent = t("Примеры работ") + " " + (index + 1) + " / " + works.length;
    photo.src = works[index].data;
  };
  const dialog = node("dialog", {class: "booking-dialog store-viewer", "aria-labelledby": title.id}, [
    node("div", {class: "booking-dialog-heading"}, [title, close]), photo,
    works.length > 1 && node("div", {class: "booking-actions"}, [
      action(t("Назад"), () => move(-1)), action(t("Вперёд"), () => move(1))
    ])
  ]);
  dialog.onkeydown = event => {
    if (event.key === "ArrowLeft") move(-1);
    if (event.key === "ArrowRight") move(1);
  };
  dialog.onclose = () => { dialog.remove(); if (document.activeElement === document.body) trigger.focus({preventScroll: true}); };
  trigger.closest(".booking-stage").append(dialog);
  move(0);
  dialog.showModal();
}

export function storefront({data, config, master, phone, staffPhoto, classicDetails, navigation,
  t, locale, state, save, book, choose}) {
  const {branch, catalog, performers, works} = data;
  const theme = config.content.theme;
  const name = master?.name || theme.name?.trim() || branch.name;
  const mounts = [];
  const refresh = new Map();
  const cover = document.querySelector(".booking-studio .booking-photo-cover img");
  const logo = document.querySelector(".booking-brand .booking-logo");
  const portrait = master?.photo_available ? staffPhoto(master.id, "store-portrait") :
    logo && !logo.hidden && logo.cloneNode();
  const description = plain(data.master_description || branch.description || theme.description);
  const bio = node("div", {class: "store-bio"}, [description]);
  const expand = action(t("Развернуть"), () => {
    const open = bio.classList.toggle("expanded");
    expand.setAttribute("aria-expanded", String(open));
    expand.textContent = t(open ? "Свернуть" : "Развернуть");
  }, {...quiet, hidden: true, "aria-expanded": "false"});
  const copy = (value, label) => {
    const result = node("span", {role: "status"});
    return node("span", {}, [action(t(label), async () => {
      try {
        await navigator.clipboard.writeText(value);
        result.textContent = t("Скопировано");
      } catch { result.textContent = t("Не удалось скопировать"); }
    }, quiet), result]);
  };
  const map = node("div", {class: "store-map", hidden: true});
  const toggle = action(t("На карте"), () => {
    map.hidden = !map.hidden;
    toggle.setAttribute("aria-expanded", String(!map.hidden));
    toggle.textContent = t(map.hidden ? "На карте" : "Скрыть карту");
    if (map.hidden) {
      map.replaceChildren();
      toggle.focus();
    } else {
      if (!showPoint(map, branch.map_point)) map.append(t("Карта недоступна"));
      map.append(action(t("Закрыть"), () => toggle.click(), quiet));
    }
  }, {"aria-expanded": "false"});
  const address = branch.address && node("div", {class: "store-address"}, [
    node("div", {}, [icon("pin"), " ", branch.address]),
    node("div", {class: "store-actions"}, [
      branch.map_point?.confirmed && toggle, copy(branch.address, "Скопировать адрес"),
      branch.map_url?.startsWith("https://") && node("a", {class: "booking-button",
        href: branch.map_url, target: "_blank", rel: "noopener noreferrer"}, [t("Открыть карту")])
    ]), map, muted([branch.landmarks, branch.directions].filter(Boolean).join(" · "))
  ]);
  if (address) address.onkeydown = event => {
    if (!map.hidden && event.key === "Escape") toggle.click();
  };
  const info = node("div", {class: "store-info"}, [
    cover && !cover.hidden && image(cover.currentSrc || cover.src),
    node("div", {class: "store-copy"}, [
      node("div", {class: "store-identity"}, [portrait, node("div", {}, [master && muted(master.specialization)])]),
      description && [bio, expand],
      phone && node("div", {class: "store-actions"}, [
        node("a", {class: "booking-button", href: phone.href}, [t("Позвонить"), " ", phone.textContent]),
        copy(phone.textContent, "Скопировать номер")
      ]), address
    ])
  ]);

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
      node("div", {class: "store-heading"}, [node("h3", {}, [label, " ", muted(count)]), arrows]), track
    ]);
  }

  function card(item, type, content, select, terms) {
    const available = item.bookable !== false;
    const details = action(content, event => classicDetails(item.name, type, item.id,
      terms ? [node("p", {}, [terms])] : [], available && select, event.currentTarget),
    {class: "booking-button store-details"});
    return node("article", {class: "store-card"}, [details, available ?
      action(t("Записаться"), select, {class: "booking-button booking-primary",
        "aria-label": t("Записаться") + " · " + item.name}) : muted(t("Запись недоступна"))]);
  }
  const labels = config.content.terminology || {};
  const elements = [info,
    !master && rail("staff", t(labels.performers || "Специалисты"), performers.length, performers.map(item =>
      card(item, "performer", [
        item.photo_available ? staffPhoto(item.id, "store-portrait") :
          node("span", {class: "store-initial", "aria-hidden": "true"}, [item.name.slice(0, 1)]),
        node("strong", {}, [item.name]), muted(plain(item.public_description))
      ], () => choose(item.id)))),
    rail("services", t(labels.services || "Услуги"), catalog.total, catalog.items.map(item => {
      const terms = conditions(item.conditions, locale, t);
      return card(item, "service", [item.gallery[0] && image(item.gallery[0].data),
        node("span", {}, [muted(item.category.name), node("strong", {}, [item.name]), terms])
      ], () => book(item.id), terms);
    })),
    rail("works", t("Примеры работ"), works.length, works.map((work, index) =>
      action(image(work.thumb || work.data), event => viewer(works, index, event.currentTarget, t),
        {class: "booking-button store-card store-details", "aria-label": t("Примеры работ") + " " + (index + 1)}))),
    node("footer", {class: "store-section"}, [
      config.content.consents.filter(row => row.required).map(row => row.url?.startsWith("https://")
        ? node("a", {href: row.url, target: "_blank", rel: "noopener"}, [row.text || t("Условия")])
        : node("p", {}, [row.text || t("Условия")])),
      action(t("Мои записи"), () => navigation.querySelector("button").click())
    ])
  ];
  function mount(stage) {
    info.querySelector(".store-identity div").prepend(stage.querySelector("h2"));
    info.querySelector("h2").focus({preventScroll: true});
    const observer = new ResizeObserver(entries => {
      if (!info.isConnected) return observer.disconnect();
      for (const {target} of entries) {
        if (target === bio && !bio.classList.contains("expanded")) expand.hidden = bio.scrollHeight <= bio.clientHeight + 1;
        else refresh.get(target)?.();
      }
    });
    if (description) observer.observe(bio);
    mounts.forEach(start => start(observer));
    for (const img of stage.querySelectorAll("img")) {
      img.onerror = () => { img.hidden = true; };
      if (img.complete && !img.naturalWidth) img.hidden = true;
    }
  }
  return {name, elements, mount};
}
