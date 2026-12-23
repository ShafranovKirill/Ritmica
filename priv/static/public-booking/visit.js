import {storefront} from "./storefront.js";
import {node, action, choice} from "./dom.js";
import {formatting} from "./format.js";
import {entity} from "./selection.js";

const terms = row => ["price_minor", "price_ceiling_minor", "currency", "duration_minutes", "prepayment_required"]
  .map(key => row[key] ?? null).join("|");

export function visitFlow({api, staffPhoto, classicDetails, navigation, branch, offers, config, locale, t, show, loading, status, checkout, phone, stage, blocked, clear}) {
  const {today, addDays, dateLabel, clock, price} = formatting(locale);
  const zone = branch.time_zone;
  const first = today(zone);
  const master = config.business_mode === "master";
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
  const save = () => history.replaceState({visit: state, version: config.version}, "");
  const stop = () => request?.abort();
  const back = () => state.depth ? history.back() : render({});
  const changeStaff = () => {
    if (state.depth >= 2) history.go(-2);
    else reset();
  };
  const reset = () => render({});
  function push(next) {
    state.scroll = window.scrollY;
    save();
    history.pushState(null, "");
    return render({...next, depth: (state.depth || 0) + 1});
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

  async function list() {
    if (state.pinned) {
      const rows = offers.filter(row => row.performer.id === state.pinned);
      show("service", person(state.pinned)?.name || t("Услуги"), entity(rows, "service").map(item => {
        const name = item.public_name || item.name;
        return node("div", {class: "visit-card"}, [
          node("strong", {}, [name]), action(t("Записаться"),
            () => push({service: item.id, pinned: state.pinned, date: startDay}),
            {"aria-label": t("Записаться") + " · " + name})
        ]);
      }), !fixed.performer_id && back);
      window.scrollTo(0, state.scroll || 0);
      return;
    }
    show("loading", t("Онлайн-запись"), loading("list", t("Загружаем услуги…")));
    const controller = request = new AbortController();
    try {
      const data = await api("/catalog?view=catalog&branch_id=" + branch.id, null, null, controller.signal);
      if (controller.signal.aborted) return;
      if (data.version !== config.version) return outdated();
      const store = storefront({data, config, master: master && people[0], phone, staffPhoto,
        classicDetails, navigation, t, locale, state, save,
        book: id => push({service: id, date: startDay}), choose: id => push({pinned: id})});
      show("store", store.name, store.elements);
      store.mount(stage);
      window.scrollTo(0, state.scroll || 0);
    } catch (error) {
      if (!controller.signal.aborted) show("loading", t("Не удалось загрузить услуги"),
        action(t("Повторить"), () => render(state)));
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
    save();
    status(conflictMessage || "");
    conflictMessage = null;
    if (!state.service) return list();
    const params = new URLSearchParams({view: "book", service_id: state.service, branch_id: branch.id});
    if (state.pinned) params.set("performer_id", state.pinned);
    show("loading", t("Выберите дату и время"), loading("calendar", t("Загружаем расписание…")), back);
    const controller = request = new AbortController();
    try {
      const result = await api("/catalog?" + params, null, null, controller.signal);
      if (controller.signal.aborted) return;
      if (result.version !== config.version || result.destination === "unavailable") return outdated();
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
    } catch {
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
    const index = Math.floor((Date.parse(state.date) - Date.parse(first)) / 86400000 / 8);
    const from = addDays(first, index * 8);
    const until = addDays(from, 7);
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
    const days = Array.from({length: 8}, (_, i) => {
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
    show("availability", page.service.name, [
      descriptions.size === 1 && node("p", {class: "booking-muted"}, [[...descriptions][0]]),
      filters ? node("div", {class: "booking-actions"}, [
        page.service.any_allowed && filter({id: "any", name: t("Любой специалист")}), staff.map(filter)
      ]) : node("strong", {}, [person(state.filter)?.name]),
      state.pinned && !master && !fixed.performer_id && !fixed.service_id &&
        action(t("Изменить специалиста"), changeStaff, {class: "booking-button booking-quiet"}),
      !state.filter ? node("p", {}, [t("Выберите специалиста")]) : [
        node("div", {class: "visit-month"}, [
          action("←", () => pick(addDays(from, -8)), {disabled: from <= first, "aria-label": t("Предыдущие даты")}),
          node("strong", {}, [[...new Set([label(from, "month"), label(until, "month")])].join(" — ")]),
          action("→", () => pick(addDays(from, 8)), {disabled: until >= limit, "aria-label": t("Следующие даты")})
        ]),
        node("label", {class: "booking-field"}, [input]),
        node("div", {class: "visit-days"}, days),
        zone !== Intl.DateTimeFormat().resolvedOptions().timeZone && node("p", {class: "booking-muted"}, [t("Время локации") + " · " + zone]),
        output
      ]
    ], !fixed.service_id && back);
    const active = days.find(button => button.dataset.date === state.date);
    if (focus === "staff") stage.querySelector("[data-staff][aria-pressed=true]")?.focus();
    if (focus === "day") active?.focus({preventScroll: true});
    if (active?.parentElement) active.parentElement.scrollLeft = active.offsetLeft - 8;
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
            if (!quote?.offer_token || terms(quote) !== terms(option)) return conflict(!!quote);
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
            status(t("Ближайшее время") + " · " + dateLabel(state.date, true));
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
        if (!exhausted) output.append(action(t("Найти ближайшее время"), () => load(true)));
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
          output.append(node("h3", {}, [t(key)]), grid);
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
  return {restore, change, conflict, reset, stop, snapshot: () => state};
}
