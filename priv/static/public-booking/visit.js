import {storefront, conditions} from "./storefront.js";
import {photoViewer} from "./store-gallery.js";
import {photoLoading} from "./photo-loading.js";
import {node, action, choice, icon} from "./dom.js";
import {formatting} from "./format.js";
import {entity} from "./selection.js";

const terms = row => ["price_minor", "price_ceiling_minor", "currency", "duration_minutes", "prepayment_required"]
  .map(key => row[key] ?? null).join("|");

export function visitFlow({preview, api, staffPhoto, branch, offers, config, locale, t, show, loading, status, checkout, phone, stage, blocked, clear}) {
  const {today, addDays, dateLabel, clock, price} = formatting(locale);
  const zone = branch.time_zone;
  const first = today(zone);
  const master = config.business_mode === "master";
  const labels = config.content.terminology || {};
  const any = {"Специалисты":"Любой специалист","Тренеры":"Любой тренер","Врачи":"Любой врач",
    "Мастера":"Любой мастер","Стилисты":"Любой стилист","Преподаватели":"Любой преподаватель",
    "Инструкторы":"Любой инструктор","Нотариусы":"Любой нотариус","Солярии":"Любой солярий",
    "Места":"Любое место","Залы":"Любой зал","Боксы/Посты":"Без предпочтений"};
  const services = entity(offers, "service");
  const people = entity(offers, "performer");
  const person = id => people.find(item => item.id === id);
  const service = id => services.find(item => item.id === id);
  const history = window.history;
  const closed = new Set();
  const dayKey = day => [state.service, state.filter, day].join("/");
  let state, request, page, conflictMessage;
  const initial = {...config.session, ...config.preselection};
  const fixed = config.locked || {};
  const raw = config.invitation?.starts_at || initial.starts_at;
  const localDay = value => new Intl.DateTimeFormat("sv-SE", {timeZone: zone}).format(new Date(value));
  const suggested = raw ? localDay(raw) : new URLSearchParams(location.search).get("date");
  const horizon = addDays(first, branch.booking_horizon_days);
  const startDay = /^\d{4}-\d\d-\d\d$/.test(suggested) && suggested >= first && suggested <= horizon &&
    Number.isFinite(Date.parse(suggested)) && addDays(suggested, 0) === suggested ? suggested : first;
  const start = {service: initial.service_id, pinned: initial.performer_id, date: startDay, start: raw};
  const query = new URLSearchParams(location.search);
  const fields = {view: "view", service: "service_id", pinned: "performer_id", marker: "terms",
    category: "category_id", q: "q", branch: "branch_id"};
  if (query.has("view")) {
    for (const [key, param] of Object.entries(fields)) {
      const value = query.get(param);
      if (value !== null && ["service", "pinned"].includes(key)) {
        start[key] = /^[1-9]\d*$/.test(value) && Number.isSafeInteger(Number(value)) ? Number(value) : -1;
      } else start[key] = value ?? undefined;
    }
    if (!start.view || ["id", "work_id", "session_id"].some(key => query.has(key))) start.view = "invalid";
  }
  function save(done = false) {
    const url = new URL(location.href);
    if (state.view && !done) url.searchParams.set("booking", "1");
    if (state.view || url.searchParams.has("view")) {
      for (const [key, param] of Object.entries(fields)) {
        if (!done && state[key] != null && state[key] !== "") url.searchParams.set(param, state[key]);
        else url.searchParams.delete(param);
      }
    }
    history.replaceState(done ? null : {visit: state, version: config.version}, "", url);
  }
  const stop = () => request?.abort();
  const back = () => state.depth ? history.back() : render({});
  const reset = () => render({});
  const changeStaff = () => state.homeDepth != null && state.depth > state.homeDepth
    ? history.go(state.homeDepth - state.depth) : push({});
  const controls = () => [...stage.querySelectorAll("button")].filter(button => button.getClientRects().length);
  function push(next) {
    if (!next.view && !next.service && state.homeDepth != null && state.depth > state.homeDepth) {
      return history.go(state.homeDepth - state.depth);
    }
    state.scroll = window.scrollY;
    state.focus = controls().indexOf(document.activeElement);
    const card = document.activeElement.closest(".store-card");
    state.item = card?.querySelector("[data-item]")?.dataset.item;
    state.action = document.activeElement.classList.contains("booking-primary");
    save();
    history.pushState(null, "");
    return render({...next, homeDepth: state.homeDepth, depth: (state.depth || 0) + 1});
  }
  function restore() {
    const saved = history.state;
    return render((saved?.version === config.version && saved.visit) || start);
  }
  window.addEventListener("popstate", () => {
    if (blocked()) {
      history.pushState({visit: state, version: config.version}, "");
      return;
    }
    restore();
  });
  history.scrollRestoration = "manual";

  function unavailable() {
    show("store", t("Запись недоступна"), [
      state.pinned && state.service && action(t(labels.services || "К услугам специалиста"),
        () => push({view: "catalog", pinned: state.pinned})),
      !fixed.performer_id && action(t("К локации"), reset)
    ], back);
  }

  function confirm(data) {
    show("store", t("Условия изменились"), [
      node("p", {}, [data.service.name, " · ", data.profile?.name, " ", conditions(data.service.conditions, locale, t)]),
      action(t("Подтвердить условия"), () => render({...state, marker: data.service.terms, option: null, start: null}))
    ], back);
  }

  function localizedCatalog(data) {
    if (locale === "en") {
      for (const item of [data.service, ...(data.catalog?.items || []), ...(data.works || []).map(work => work.service)]) {
        const name = item && service(item.id)?.public_name_en;
        if (name) item.name = name;
      }
    }
    return data;
  }

  async function list(params) {
    show("loading", t("Онлайн-запись"), loading("list", t("Загружаем услуги…")), state.view && back);
    const controller = request = new AbortController();
    const current = state;
    const read = async (offset, source = params) => {
      const search = new URLSearchParams(source);
      if (current.q) search.set("q", current.q);
      if (current.category) search.set("category_id", current.category);
      if (offset) search.set("offset", offset);
      const data = await api("/catalog?" + search + "&lang=" + locale, null, null, controller.signal);
      if (controller.signal.aborted || current !== state) throw new Error("cancelled");
      if (data.version !== config.version) {
        outdated();
        throw new Error("version");
      }
      return localizedCatalog(data);
    };
    try {
      const data = await read(0);
      if (data.destination === "confirm_terms") return confirm(data);
      if (data.destination === "unavailable" ||
          (state.view === "gallery" && !data.works.length)) return unavailable();
      if (data.service) state.marker = data.service.terms;
      const catalog = data.catalog;
      for (let i = 1; i < state.pages && catalog.remaining; i++) {
        const next = (await read(catalog.items.length)).catalog;
        catalog.items.push(...next.items);
        catalog.remaining = next.remaining;
      }
      save();
      const open = (view, item, staff) => {
        if (view === "profile" && item) Object.assign(state, {pinned: staff.id, marker: staff.terms});
        push(view ? {view, service: item?.id, pinned: staff?.id ?? state.pinned,
          marker: staff?.terms || item?.terms, date: startDay} : {});
      };
      const assets = photoLoading(controller.signal);
      const workRequests = new WeakMap();
      async function viewWork(work, trigger) {
        const gallery = new URLSearchParams({view: "gallery", branch_id: branch.id});
        if (current.pinned) gallery.set("performer_id", current.pinned);
        const viewer = photoViewer({
          photos: data.works, index: data.works.indexOf(work), trigger, label: t("Примеры работ"), t, assets,
          pending: true, signal: controller.signal,
          details: ({service}, close) => service ? [
            node("div", {class: "store-viewer-conditions"}, [
              node("strong", {}, [service.name]), node("span", {}, [conditions(service.conditions, locale, t)])
            ]),
            action(t("Записаться"), () => { close(); open("book", service); }, {
              class: "booking-button booking-primary", "aria-label": t("Записаться") + " · " + service.name
            })
          ] : []
        });
        if (!viewer) return;
        workRequests.set(trigger, viewer);
        trigger.setAttribute("aria-busy", "true");
        try {
          const {works} = await read(0, gallery);
          if (!viewer.active()) return;
          if (!viewer.replacePhotos(works)) {
            viewer.close();
            return work.service ? unavailable() : render(current);
          }
        } catch (error) {
          if (controller.signal.aborted || !viewer.active()) return;
          if (error.error === "not_found") {
            viewer.close();
            return unavailable();
          }
          viewer.keepPreview();
          status(t("Не удалось загрузить фото"));
        } finally {
          if (workRequests.get(trigger) === viewer) {
            workRequests.delete(trigger);
            trigger.removeAttribute("aria-busy");
          }
        }
      }
      const store = storefront({data, viewWork, config, master: master && people[0], phone, staffPhoto, assets, signal: controller.signal,
        open, t, locale, state, save, loading, fetchPage: async offset => (await read(offset)).catalog,
        book: (item, staff) => open("book", item, staff), choose: id => push({view: "catalog", pinned: id})});
      // show() cancels the previous screen. Keep the controller for paging and photos.
      request = null;
      show("store", store.name, store.elements, state.view && back);
      request = controller;
      store.mount(stage, controller.signal);
      window.scrollTo(0, state.scroll || 0);
      if (state.focus >= 0) {
        const buttons = controls();
        const match = state.item && buttons.find(button => button.dataset.item === state.item);
        const target = (match && state.action && match.closest("article").querySelector(".booking-primary")) ||
          match || buttons[Math.min(state.focus, buttons.length - 1)];
        target?.focus({preventScroll: true});
        target?.scrollIntoView({block: "nearest", inline: "nearest"});
      }
    } catch (error) {
      if (controller.signal.aborted) return;
      if (error.error === "not_found") return unavailable();
      show("loading", t("Не удалось загрузить услуги"), action(t("Повторить"), () => render(state)), back);
    }
  }

  async function render(next) {
    stop();
    clear();
    state = {...next};
    if (state.date < first) {
      state.date = first;
      state.start = state.option = null;
    }
    if (fixed.performer_id) state.pinned = initial.performer_id;
    if (fixed.service_id) state.service = initial.service_id;
    if (!state.view && state.pinned && !state.service) state.view = "catalog";
    if (!state.view && !state.service) state.homeDepth = state.depth || 0;
    if (state.view) state.branch ??= branch.id;
    save();
    status(conflictMessage || "");
    conflictMessage = null;
    const view = state.view || (state.service ? "book" : "catalog");
    if (state.branch != null && String(state.branch) !== String(branch.id)) return unavailable();
    const params = new URLSearchParams({view, branch_id: branch.id});
    if (state.service) params.set("service_id", state.service);
    if (state.marker) params.set("terms", state.marker);
    if (state.pinned) params.set("performer_id", state.pinned);
    if (view === "book" && !state.service && state.pinned) {
      params.set("view", "catalog");
      state.view = "catalog";
    }
    if (params.get("view") !== "book") return list(params);
    show("loading", t("Выберите дату и время"), loading("calendar", t("Загружаем расписание…")), back);
    const controller = request = new AbortController();
    try {
      const result = localizedCatalog(await api("/catalog?" + params + "&lang=" + locale, null, null, controller.signal));
      if (controller.signal.aborted) return;
      if (result.version !== config.version) return outdated();
      if (result.destination === "unavailable") return unavailable();
      if (result.destination === "confirm_terms") return confirm(result);
      state.marker = result.service.terms;
      if (!service(state.service) || (result.performer_id && !person(result.performer_id))) return outdated();
      page = result;
      const staff = page.performers.filter(item => item.bookable);
      const auto = page.service.any_allowed;
      const single = auto && staff.length === 1;
      if (state.filter && state.filter !== "any" && !page.performer_id &&
          !staff.some(item => item.id === state.filter)) return outdated();
      state.filter = page.performer_id || (single ? staff[0].id :
        staff.find(item => item.id === state.filter)?.id || (auto ? "any" : null));
      state.date ||= first;
      calendar();
    } catch (error) {
      if (!controller.signal.aborted && error.error === "not_found") return unavailable();
      if (!controller.signal.aborted) show("loading", t("Не удалось загрузить услуги"),
        action(t("Повторить"), () => render(state)), back);
    }
  }

  function outdated() {
    show("loading", t("Форма обновилась"), action(t("Открыть актуальную форму"), () => location.reload()));
  }

  function calendar(focus, data) {
    stop();
    save();
    const staff = page.performers.filter(item => item.bookable);
    const choose = id => {
      Object.assign(state, {filter: id, start: null, option: null});
      status("");
      calendar("staff");
    };
    const filters = !master && !state.pinned && !(staff.length === 1 && page.service.any_allowed);
    const filter = item => action(item.name, () => choose(item.id), {
      "data-staff": item.id, "aria-pressed": String(state.filter === item.id)
    });
    const output = node("div", {class: "visit-results", "aria-live": "polite"});
    const week = 7;
    const elapsed = (Date.parse(state.date) - Date.parse(first)) / 86400000;
    const from = addDays(first, Math.floor(elapsed / week) * week);
    const until = addDays(from, week - 1);
    const limit = state.limit || horizon;
    const pick = date => {
      Object.assign(state, {date, start: null, option: null});
      status("");
      calendar("day");
    };
    const label = (day, key) => new Intl.DateTimeFormat(locale, {[key]: key === "month" ? "long" : "short", timeZone: "UTC"}).format(new Date(day));
    const input = node("input", {type: "date", min: first, max: limit, value: state.date, "aria-label": t("Дата")});
    input.onchange = () => {
      if (input.value && input.validity.valid && !closed.has(dayKey(input.value))) pick(input.value);
      else input.value = state.date;
    };
    const days = Array.from({length: week}, (_, i) => {
      const day = addDays(from, i);
      return action([label(day, "weekday"), node("strong", {}, [Number(day.slice(-2))])], () => pick(day), {
        "data-date": day, "aria-label": dateLabel(day, true), "aria-pressed": String(day === state.date),
        "aria-current": day === first ? "date" : null, disabled: day > limit || closed.has(dayKey(day))
      });
    });
    const selected = offers.filter(item => item.service.id === state.service &&
      (state.filter === "any" ? staff.some(row => row.id === item.performer.id && row.any_allowed) :
        item.performer.id === state.filter));
    const descriptions = new Set(selected.map(item => [item.duration_minutes + t(" мин"),
      item.price_minor != null && price(item)].filter(Boolean).join(" · ")));
    const specialist = !filters && person(state.filter);
    show("availability", t("Выберите дату и время"), [
      node("div", {class: "visit-summary"}, [
        specialist?.photo_available ? staffPhoto(specialist.id, "visit-avatar") :
          page.service.gallery?.[0] && node("img", {src: page.service.gallery[0].thumb || page.service.gallery[0].data, alt: ""}),
        node("div", {}, [
          node("strong", {}, [page.service.name]),
          specialist && node("div", {}, [specialist.name]),
          descriptions.size === 1 && node("div", {class: "booking-muted"}, [[...descriptions][0]])
        ])
      ]),
      filters && node("div", {class: "booking-actions"}, [
        page.service.any_allowed && filter({id: "any", name: t(any[labels.performers] || "Любой специалист")}), staff.map(filter)
      ]),
      state.pinned && !master && !fixed.performer_id && !fixed.service_id &&
        action(t(labels.performers || "Изменить специалиста"), changeStaff, {class: "booking-button booking-quiet"}),
      !state.filter ? node("p", {}, [t(labels.performers || "Выберите специалиста")]) : [
        node("div", {class: "visit-month"}, [
          node("label", {class: "visit-picker"}, [icon("calendar"),
            node("strong", {}, [[...new Set([label(from, "month"), label(until, "month")])].join(" — ")]), input]),
          action(icon("previous"), () => pick(addDays(from, -week)), {disabled: from <= first, "aria-label": t("Предыдущие даты")}),
          action(icon("next"), () => pick(addDays(from, week)), {disabled: until >= limit, "aria-label": t("Следующие даты")})
        ]),
        node("div", {class: "visit-days"}, days),
        node("div", {class: "visit-date", "aria-live": "polite"}, [t("Выберите время"), " · ", dateLabel(state.date)]),
        zone !== Intl.DateTimeFormat().resolvedOptions().timeZone && node("p", {class: "booking-muted"}, [t("Время локации") + " · " + zone]),
        output
      ]
    ], !fixed.service_id && back);
    const active = days.find(button => button.dataset.date === state.date);
    if (focus === "staff") stage.querySelector("[data-staff][aria-pressed=true]")?.focus();
    if (focus === "day") active?.focus({preventScroll: true});
    if (!state.filter) return;
    if (data) results(data);
    else load();

    async function load(search = false, option = null) {
      stop();
      const controller = request = new AbortController();
      output.replaceChildren(loading("calendar", t("Загружаем расписание…")));
      const params = new URLSearchParams({view: option ? "time" : "starts", date: state.date,
        branch_id: branch.id, service_id: state.service, performer_id: option?.performer_id || state.filter});
      if (search) params.set("search", "next");
      if (option) params.set("starts_at", option.starts_at);
      if (option) params.set("week_start", state.date);
      try {
        while (true) {
          const result = await api("/availability?" + params, null, null, controller.signal);
          if (controller.signal.aborted) return;
          if (result.form_version !== config.version) return outdated();
          if (option) {
            const quote = result.options.find(row => row.performer_id === option.performer_id &&
              Date.parse(row.starts_at) === Date.parse(option.starts_at));
            if (!quote || (!preview && !quote.offer_token) || terms(quote) !== terms(option)) return conflict(!!quote);
            if (!state.option) {
              state.start = null;
              save();
              history.pushState(null, "");
              state.depth = (state.depth || 0) + 1;
            }
            state.option = {id: option.performer_id, terms: terms(option)};
            state.start = option.starts_at;
            save();
            return checkout(service(state.service), person(option.performer_id), state.date, quote);
          }
          if (search && result.continue_after) {
            params.set("date", result.continue_after);
            continue;
          }
          if (search && result.date) {
            state.date = result.date;
            return calendar("day", result);
          }
          return results(result, search);
        }
      } catch {
        if (!controller.signal.aborted) output.replaceChildren(node("p", {}, [t("Не удалось загрузить время")]),
          action(t("Повторить"), () => load(search, option)));
      }
    }

    function results(result, exhausted = false) {
      if (result.last_date && result.last_date !== limit) {
        state.limit = result.last_date;
        if (state.date > state.limit) return pick(first);
        return calendar(focus, result);
      }
      if (!result.closed && !exhausted) {
        closed.delete(dayKey(state.date));
        active.disabled = false;
      }
      if (result.closed) {
        closed.add(dayKey(state.date));
        if (document.activeElement === active) input.focus({preventScroll: true});
        active.disabled = true;
      }
      const starts = result.starts;
      if (starts.some(row => row.options.some(item => !person(item.performer_id)))) return outdated();
      const time = row => clock(row.starts_at, zone);
      const labels = starts.map(time);
      const display = row => {
        const value = time(row);
        if (labels.indexOf(value) === labels.lastIndexOf(value)) return value;
        const parts = new Intl.DateTimeFormat(locale, {timeZone: zone, timeZoneName: "longOffset"}).formatToParts(new Date(row.starts_at));
        return value + " " + parts.find(part => part.type === "timeZoneName").value;
      };
      function select(row) {
        if (state.option) {
          const match = row.options.find(item => item.performer_id === state.option.id);
          if (!match || terms(match) !== state.option.terms) return conflict(!!match);
          return load(false, match);
        }
        if (!row.choice_required) return load(false, row.options[0]);
        output.replaceChildren(node("h3", {tabindex: "-1"}, [display(row)]), ...row.options.map(item =>
          choice(person(item.performer_id)?.name, [price(item), item.duration_minutes + t(" мин"),
            item.prepayment_required && t("Предоплата")].filter(Boolean).join(" · "), "person", () => load(false, item))),
          action(t("Назад"), () => results(result)));
        output.firstChild.focus();
      }
      if (state.start) {
        const match = starts.find(item => Date.parse(item.starts_at) === Date.parse(state.start));
        if (match) {
          state.start = null;
          return select(match);
        }
        return conflict(false);
      }
      output.replaceChildren();
      if (!starts.length) {
        output.append(node("p", {}, [exhausted ? t("Свободного времени больше нет. Измените выбор.") :
          result.closed ? t("В этот день нет приёма") : t("На эту дату свободного времени нет")]));
        if (!exhausted) output.append(action(t("Найти ближайшее время"), () => load(true),
          {class: "booking-button booking-primary"}));
        else if (phone) output.append(phone.cloneNode(true));
        return;
      }
      const groups = new Map();
      for (const row of starts) {
        const hour = Number(time(row).slice(0, 2));
        const key = ["Ночь", "Утро", "День", "Вечер"][Math.floor(hour / 6)];
        if (!groups.has(key)) {
          const grid = node("div", {class: "visit-times"});
          groups.set(key, grid);
          const symbol = key === "Утро" ? "sunrise" : key === "День" ? "sun" : "moon";
          output.append(node("h3", {}, [icon(symbol), t(key)]), grid);
        }
        const amount = row.price_from_minor != null ? t("от ") + String(row.price_from_minor / 100).replace(".", locale === "ru" ? "," : ".")
          : row.choice_required && row.currency ? price(row.options[0]) : null;
        groups.get(key).append(action([display(row), amount && node("small", {}, [amount])], () => select(row)));
      }
    }
  }
  function change() {
    if (state.option && state.depth) return history.back();
    state.start = state.option = null;
    calendar();
  }
  function conflict(changed) {
    const message = t(changed ? "Условия изменились. Проверьте цену и выберите время заново." :
      "Это время уже заняли. Выберите другое");
    if (state.option && state.depth) {
      conflictMessage = message;
      return history.back();
    }
    state.start = state.option = null;
    clear();
    calendar();
    status(message);
  }
  return {restore, finish: () => save(true), change, conflict, reset, stop, snapshot: () => state};
}
