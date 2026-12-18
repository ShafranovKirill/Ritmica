import {installPhoneFields, phoneValue, preparePhone} from "./workplace/phone-field.js";
import {positionMenu} from "./workplace/select-menu.js";

(() => {
  const root = document.querySelector("#public-booking");
  if (!root) return;
  installPhoneFields();

  const config = JSON.parse(root.dataset.config);
  const preview = root.dataset.preview && JSON.parse(root.dataset.preview);
  const locale = document.documentElement.lang === "en" ? "en" : "ru";
  const t = text => locale === "en" ? window.ritmicaBookingEnglish?.[text] || text : text;
  const frameOrigins = JSON.parse(root.dataset.frameOrigins || "[]");
  let parentOrigin;
  let funnelToken = root.dataset.funnelToken;
  const funnelSteps = new Set(["opened"]);
  let dirty = false;
  const sentResults = new Set();

  function notifyParent(type, data) {
    if (parentOrigin) window.parent.postMessage({type, version: 1, ...data}, parentOrigin);
  }

  if (!preview && window.parent !== window) {
    window.addEventListener("message", event => {
      if (event.source !== window.parent || event.data?.type !== "ritmica:connect" ||
          event.data.version !== 1 || (event.origin !== location.origin && !frameOrigins.includes(event.origin))) return;
      parentOrigin = event.origin;
      notifyParent("ritmica:dirty", {value: dirty, language: locale});
    });
    document.addEventListener("keydown", event => {
      if (event.key === "Escape" && root.dataset.mode === "modal" &&
          !event.defaultPrevented && !document.querySelector("dialog[open]")) {
        notifyParent("ritmica:close-booking");
      }
    });
  }

  const about = document.querySelector("[data-booking-about]");
  const aboutDialog = document.querySelector("[data-booking-about-dialog]");
  about?.addEventListener("click", () => {
    track("details");
    aboutDialog.showModal();
  });
  aboutDialog?.addEventListener("close", () => about.focus({preventScroll: true}));

  const languageKey = "ritmica-booking-language:" + config.catalog.slug + ":" + config.form_id;
  const languageURL = new URL(location.href);
  if (!preview && !languageURL.searchParams.has("lang")) {
    try {
      const language = localStorage.getItem(languageKey);
      if (["en", "ru"].includes(language) && language !== locale) {
        languageURL.searchParams.set("lang", language);
        location.replace(languageURL);
        return;
      }
    } catch { /* The form language still applies. */ }
  }

  let previewConflict = preview?.example === "conflict";
  document.querySelector("[data-preview-reset]")?.addEventListener("click", () => location.reload());
  for (const image of document.querySelectorAll(".booking-photo img, .booking-logo")) {
    image.addEventListener("error", () => { image.hidden = true; });
    if (image.complete && !image.naturalWidth) image.hidden = true;
  }
  const {catalog} = config;
  let content = config.content;
  let methods = config.available_login_methods;
  const serviceName = (service, fallback = service?.name) =>
    (locale === "en" && service?.public_name_en) || service?.public_name || fallback;
  let offers = catalog.offerings;
  const classic = config.form_type === "classic";
  const individual = config.form_type === "custom" ? content.individual : null;
  const quoted = classic || individual;
  const conditional = config.form_type === "custom" ? content.conditional : null;
  const groupKind = conditional?.kind;
  const passMode = () => service?.pass_required ? "required" : conditional?.pass_mode;
  const locked = config.locked || {};
  const individualOrder = individual?.format === "short" ? ["service", "performer", "time"] : individual?.order;
  const preset = {...config.session, ...config.preselection};
  const booking = content.blocks.booking || {};
  const scenario = content.paths[0];
  const groups = config.groups && content.paths.includes("group_schedule");
  const tokenKey = "ritmica-booking:" + catalog.slug + (config.url?.includes("/f/") ? ":" + config.form_id : "");
  const paymentKey = tokenKey + ":payment";
  const historyKey = tokenKey + ":history-login";
  const historyRequested = !preview && new URLSearchParams(location.search).get("history") === "1";
  const navigation = document.querySelector("[data-booking-navigation]");
  const locationControl = document.querySelector("[data-booking-location]");
  const stage = root.querySelector("[data-booking-stage]");
  const notice = root.querySelector("[data-booking-status]");
  const labels = {name: t("Имя"), phone: t("Телефон"), email: t("Почта для уведомлений"), comment: t("Комментарий")};
  const consentLabels = {analytics: t("Согласие на аналитику"), marketing: t("Согласие на маркетинг")};
  const providers = {sms: "SMS", call: t("Звонок"), vk: "VK ID", telegram: "Telegram Login", email: t("Почта")};
  const unique = (items, key) => [...new Map(items.map(item => [item[key], item])).values()];
  const entity = (items, key) => unique(items.map(item => item[key]), "id");
  const lookup = (key, id) => entity(offers, key).find(item => item.id === id);
  const setStatus = message => { notice.textContent = message; };
  const today = zone => new Intl.DateTimeFormat("sv-SE", {timeZone: zone}).format(new Date());
  const clock = (value, zone) => new Intl.DateTimeFormat(locale, {
    hour: "2-digit", minute: "2-digit", hourCycle: "h23", timeZone: zone
  }).format(new Date(value));
  const dateLabel = (date, full = false) => new Intl.DateTimeFormat(locale, {
    day: "numeric", month: "long", ...(full ? {year: "numeric"} : {}), timeZone: "UTC"
  }).format(new Date(date + "T12:00:00Z"));
  const addDays = (date, count) => new Date(Date.parse(date + "T12:00:00Z") + count * 86400000)
    .toISOString().slice(0, 10);
  const money = (minor, currency) => new Intl.NumberFormat(locale, {
    style: "currency", currency, maximumFractionDigits: 2
  }).format(minor / 100);
  const ceiling = offer => offer.price_ceiling_minor ?? (offer.inherits_price ? offer.service?.price_max_minor : null);
  const price = offer => ceiling(offer) > offer.price_minor
    ? money(offer.price_minor, offer.currency) + "–" + money(ceiling(offer), offer.currency)
    : money(offer.price_minor, offer.currency);

  let branch = lookup("branch", preset.branch_id);
  let service = lookup("service", preset.service_id || (scenario === "preselected" && booking.service_id));
  let performer = lookup("performer", preset.performer_id || (scenario === "preselected" && booking.performer_id));
  let groupMode = groupKind === "group" || groups && (scenario === "group_schedule" || root.dataset.mode === "groups" || !!preset.session_id);
  let modeChosen = groupKind !== "mixed" || root.dataset.mode === "groups" || !!preset.session_id;
  let groupWeek = null;
  let groupDay = null;
  let groupPresetUsed = false;
  let passId = null;
  let passOptions = null;
  let passFingerprint = null;
  let date = branch && today(branch.time_zone);
  let datePicked = false;
  let selected = [];
  let trialServiceId = null;
  let choices = [];
  let details = {name: "", phone: "", email: "", comment: ""};
  let agreements = {};
  const storage = {
    get(key) { if (preview) return null; try { return sessionStorage.getItem(key); } catch { return null; } },
    set(key, value) { if (preview) return; try { sessionStorage.setItem(key, value); } catch { /* optional */ } },
    remove(key) { if (preview) return; try { sessionStorage.removeItem(key); } catch { /* optional */ } }
  };
  let token = window.top === window ? storage.get(tokenKey) : null;
  let identity = null;
  let emailVerified = false;
  let emailAttempt = null;
  let attempt = null;
  let command = null;
  let rendered = 0;
  let currentStep = null;
  let historyBack = next;
  let visitCommand = null;
  let classicPath = null;
  let weekStart = null;
  let calendarRequest = null;
  let calendarData = null;
  let individualTime = null;
  let optionStart = null;
  let individualEdit = false;
  let branchView = individual?.branch_view || "list";

  // The public booking page renders the same SaladUI controls without a LiveView socket.
  function bindSelect(field, onSelect) {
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
        positionMenu(trigger, list);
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
      } else if (event.key === "Escape" || (event.key === "Tab" && control.dataset.state === "open")) {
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

  const languageControl = document.querySelector("[data-booking-language]");
  const languageStateKey = languageKey + ":switch";
  let languageState;
  let pendingActions = 0;
  try {
    languageState = JSON.parse(sessionStorage.getItem(languageStateKey));
    sessionStorage.removeItem(languageStateKey);
    if (languageState?.url !== location.href || languageState.version !== config.version ||
        languageState.expires < Date.now()) languageState = null;
  } catch { /* The form still opens with its configured defaults. */ }

  const syncLanguage = languageControl && bindSelect(languageControl, language => {
    if (language === locale) return;
    if (pendingActions || ["login", "history-edit", "payment", "success"].includes(currentStep)) {
      syncLanguage(locale);
      return;
    }
    languageURL.searchParams.set("lang", language);
    try {
      sessionStorage.setItem(languageStateKey, JSON.stringify({
        url: languageURL.href, version: config.version, expires: Date.now() + 60_000,
        step: currentStep, starts: optionStart, branch: branch?.id, service: service?.id, performer: performer?.id,
        classicPath, date, weekStart, datePicked, individualTime, individualEdit,
        groupMode, modeChosen, groupPresetUsed, groupDay, branchView, selected,
        details: {name: details.name, phone: details.phone, email: details.email, comment: details.comment},
        agreements, command, emailVerified, passId, passOptions, passFingerprint,
        funnelToken, funnelSteps: [...funnelSteps]
      }));
    } catch {
      syncLanguage(locale);
      setStatus(t("Не удалось сохранить выбор для переключения языка."));
      return;
    }
    if (!preview) {
      try { localStorage.setItem(languageKey, language); } catch { /* Keep the language in the link. */ }
    }
    location.replace(languageURL);
  });

  function track(step) {
    if (funnelToken && step && !funnelSteps.has(step)) {
      funnelSteps.add(step);
      if (agreements.analytics === true) flushFunnel();
    }
  }

  async function flushFunnel() {
    if (!funnelToken || agreements.analytics !== true) return false;
    try {
      await api("/funnel", {token: funnelToken, consent: true, steps: [...funnelSteps]},
        undefined, AbortSignal.timeout(900));
      return true;
    } catch {
      return false;
    }
  }

  function publishConfirmation(ids) {
    if (!parentOrigin || agreements.analytics !== true || !ids.length || !crypto.subtle) return;
    const result = JSON.stringify([config.form_id, [...ids].sort((a, b) => a - b)]);
    if (sentResults.has(result)) return;
    sentResults.add(result);
    crypto.subtle.digest("SHA-256", new TextEncoder().encode(result)).then(hash => {
      const result_key = Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, "0")).join("");
      notifyParent("ritmica:booking-confirmed", {form_id: config.form_id, version_id: config.version, result_key});
    });
  }

  if (navigation && !preview) navigation.append(action(t("Мои записи"), () => {
    historyBack = currentStep === "contact" ? contacts : next;
    history();
  }, {class: "booking-button booking-quiet"}));

  function node(tag, attrs = {}, children = []) {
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

  function action(text, run, attrs = {}) {
    const button = node("button", {type: "button", class: "booking-button", ...attrs}, [text]);
    button.addEventListener("click", run);
    return button;
  }

  const iconPaths = {
    person: "M20 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2M12 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8Z",
    service: "M5 6h14M5 12h14M5 18h9",
    calendar: "M7 3v4m10-4v4M3 10h18M5 5h14a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2Z",
    pin: "M20 10c0 6-8 11-8 11S4 16 4 10a8 8 0 1 1 16 0ZM12 13a3 3 0 1 0 0-6 3 3 0 0 0 0 6Z",
    info: "M12 11v5m0-8v.1M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0Z",
    next: "m9 6 6 6-6 6",
    previous: "m15 6-6 6 6 6",
    check: "m5 12 4 4L19 6"
  };

  function icon(name) {
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    const path = document.createElementNS(svg.namespaceURI, "path");
    svg.setAttribute("viewBox", "0 0 24 24");
    svg.setAttribute("aria-hidden", "true");
    svg.classList.add("booking-icon");
    path.setAttribute("d", iconPaths[name]);
    svg.append(path);
    return svg;
  }

  function choice(text, detail, symbol, run, attrs = {}) {
    const button = action("", run, {class: "booking-choice", ...attrs});
    button.append(node("span", {class: "booking-choice-icon", "data-symbol": symbol}, [icon(symbol)]),
      node("span", {class: "booking-choice-copy"}, [node("strong", {}, [text]), detail && node("small", {}, [detail])]),
      button.classList.contains("booking-path") ? "" : icon("next"));
    return button;
  }

  function input(key, label, attrs = {}) {
    const {type, ...attributes} = attrs;
    const field = node(type === "textarea" ? "textarea" : "input", {
      name: key, type: type === "textarea" ? null : type, ...attributes
    });
    field.value = details[key] || "";
    if (type === "tel") preparePhone(field);
    field.addEventListener("input", () => {
      details[key] = type === "tel" ? phoneValue(field.value) : field.value;
      dirty = Object.values(details).some(Boolean);
      notifyParent("ritmica:dirty", {value: dirty, language: locale});
      if (field.hasAttribute("aria-invalid")) {
        document.getElementById(field.getAttribute("aria-describedby"))?.remove();
        field.removeAttribute("aria-invalid");
        field.removeAttribute("aria-describedby");
      }
      if (key === "email") {
        emailVerified = false;
        emailAttempt = null;
      }
    });
    return node("label", {class: "booking-field"}, [label, field]);
  }

  function checkbox(label, value, update, required = false) {
    const field = node("input", {type: "checkbox", checked: value, required});
    field.addEventListener("change", () => update(field.checked));
    return node("label", {class: "booking-check"}, [field, label]);
  }

  async function api(path, body, key, signal) {
    if (preview) return previewRequest(path, body, signal);
    const headers = {"Accept": "application/json"};
    if (body) headers["Content-Type"] = "application/json";
    if (token) headers.Authorization = "Bearer " + token;
    if (key) headers["Idempotency-Key"] = key;
    const response = await fetch(root.dataset.api + path, {
      method: body ? "POST" : "GET", headers, body: body && JSON.stringify(body), signal, cache: "no-store"
    });
    const result = await response.json();
    if (!response.ok || result.error) throw result;
    if (path === "/bookings" && body && Array.isArray(result.data)) {
      return {booking_ids: result.data, visits: result.visits || []};
    }
    return result.data;
  }

  async function previewRequest(path, body, signal) {
    if (body && path === "/bookings") {
      if (previewConflict) {
        previewConflict = false;
        throw {error: "unavailable"};
      }
      const policy = paymentPolicy();
      if (!body.pass_id && (preview.example === "payment" || policy)) {
        const amount = selectionTotal();
        return {payment_reference: "preview", status: "pending", amount_minor: amount,
          currency: selected[0].currency};
      }
      return [];
    }

    if (body && path === "/passes/applicable") return [{id: 1, available: 10}];
    if (!body && path === "/bookings") return [];
    if (body && path === "/login") return {token: "preview"};
    if (body && path === "/contact/email") return {id: "preview"};
    if (body && path === "/contact/email/verify") return {};
    if (body || !/^\/(catalog|availability)\?/.test(path)) throw {error: "not_found"};

    const url = new URL(root.dataset.api + path, location.origin);
    url.searchParams.set(preview.version ? "version" : "revision", preview.version || preview.revision);
    if (preview.target) url.searchParams.set("target", preview.target);
    if (preview.live) url.searchParams.set("live", preview.live);
    const response = await fetch(url, {headers: {"Accept": "application/json"}, signal, cache: "no-store"});
    const result = await response.json();
    if (!response.ok || result.error) throw result;
    const data = result.data;
    if (path.startsWith("/availability?")) {
      data.form_version = config.version;
      if (preview.example === "empty") {
        if (data.times) data.times = [];
        if (data.days) data.days = data.days.map(day => ({...day, available: false}));
        if (data.options) data.options = [];
        if (data.slots) data.slots = [];
        if (data.sessions) data.sessions = [];
      }
    }
    return data;
  }

  function setToken(value) {
    token = value;
    if (window.top !== window) return;
    if (value) storage.set(tokenKey, value);
    else storage.remove(tokenKey);
  }

  function errorText(error) {
    return ({
      unavailable: t("Выбранное время уже занято. Проверьте актуальное расписание."),
      contact_required: t("Подтвердите контакт, чтобы продолжить."),
      deadline_passed: t("Срок для изменения этой записи истёк."),
      invalid_transition: t("Эта запись уже изменилась. Откройте актуальный список."),
      invalid_preselection: t("Эта услуга больше недоступна для онлайн-записи."),
      consent_required: t("Проверьте обязательные согласия."),
      email_required: t("Подтвердите почту для уведомлений."),
      comment_required: t("Заполните комментарий к записи."),
      invalid_phone: t("Проверьте номер телефона."),
      invalid_input: t("Проверьте введённые данные."),
      invalid_code: t("Проверьте код."),
      pending: t("Подтверждение ещё не получено. Повторите проверку."),
      expired: t("Срок подтверждения истёк. Запросите новый код."),
      rate_limited: t("Слишком много запросов. Повторите немного позже."),
      pass_required: t("Выберите абонемент."),
      pass_unavailable: t("Недостаточно посещений или абонемент больше не действует на выбранные даты."),
      deadline_passed: t("Срок самостоятельного изменения записи истёк."),
      prepayment_required: t("Для услуги нужна предоплата. Обратитесь в студию."),
      provider_not_configured: t("Канал входа сейчас недоступен."),
      provider_unavailable: t("Канал входа сейчас недоступен."),
      not_found: t("Этот вариант больше недоступен. Обновите страницу."),
      offer_changed: t("Условия изменились. Проверьте стоимость и подтвердите запись снова."),
      temporarily_unavailable: t("Не удалось загрузить данные. Повторите попытку.")
    })[error.error] || t("Не удалось выполнить действие. Повторите попытку.");
  }

  async function pending(button, work) {
    if (button.disabled) return;
    button.disabled = true;
    pendingActions++;
    setStatus("");
    try { await work(); }
    catch (error) { setStatus(errorText(error)); }
    finally {
      pendingActions--;
      button.disabled = false;
    }
  }

  function show(step, title, elements, previous) {
    calendarRequest?.abort();
    calendarRequest = null;
    currentStep = step;
    const firstScreen = ["menu", "classic", "booking-kind"].includes(step) ||
      (step === "service" && individual?.format === "short" && !service);
    const compactHeader = !firstScreen &&
      (Boolean(previous) || ["success", "payment", "history", "history-login", "history-edit", "login", "contact"].includes(step));
    document.querySelector(".booking-page").classList.toggle("booking-in-progress", compactHeader);
    track({"booking-kind": "booking_kind", branch: "branch", "classic-branch": "branch",
      service: "service", performer: "performer", date: "time", availability: "time",
      "group-schedule": "time", contact: "contacts", login: "login", payment: "payment"}[step]);
    if (languageControl) {
      languageControl.closest(".booking-utilities").hidden = ["login", "history-edit", "payment", "success"].includes(step);
    }
    if (navigation && !preview) navigation.hidden = ["history", "history-login", "history-edit", "login", "success", "payment"].includes(step);
    if (locationControl) {
      locationControl.replaceChildren();
      if (branch) {
        const canChange = !locked.branch_id && entity(offers, "branch").length > 1 &&
          ["classic", "service", "performer", "availability", "options", "contact"].includes(step);
        locationControl.append(canChange
          ? action(branch.name, () => classicBranch(step), {"aria-label": t("Изменить адрес") + " · " + branch.name})
          : node("span", {class: "booking-muted"}, [branch.name]));
      }
    }
    const stepChanged = rendered === 0 || stage.dataset.step !== step;
    const headingHadFocus = stage.contains(document.activeElement) && document.activeElement.matches("h2");
    stage.dataset.step = step;
    rendered++;
    const heading = node("h2", {tabindex: "-1"}, [title]);
    const selection = classic && ["service", "performer", "availability", "options"].includes(step)
      ? classicSelection(step) : null;
    stage.replaceChildren(node("section", {class: "booking-stage"}, [
      previous && action(t("← Назад"), previous, {class: "booking-back"}), heading,
      individualProgress(step),
      selection ? node("div", {class: "booking-flow-grid"}, [
        node("div", {class: "booking-flow-main"}, [elements]), selection
      ]) : elements
    ]));
    if (stepChanged || headingHadFocus) {
      if (!preview?.editor || document.hasFocus()) {
        heading.focus({preventScroll: rendered === 1 || !stepChanged || firstScreen});
      }
      if (stepChanged && firstScreen) window.scrollTo({top: 0});
    }
  }

  function individualProgress(step) {
    if (!individual || groupMode || individual.format === "menu") return null;
    const steps = [
      ...(!preset.branch_id && !locked.branch_id && entity(offers, "branch").length > 1 ? ["branch"] : []),
      ...individualOrder.filter(key => !individualFixed(key) &&
        !(key === "time" ? preset.starts_at : preset[key + "_id"])),
      "contact"
    ];
    const key = ["availability", "options"].includes(step) ? "time" : step;
    const index = steps.indexOf(key);
    return index >= 0 && node("p", {class: "booking-muted booking-progress"}, [
      (locale === "en" ? "Step " : "Шаг ") + (index + 1) + " / " + steps.length
    ]);
  }

  function classicSelection(step) {
    const back = step === "options" ? classicWeek : calendarBack;
    const rows = [
      branch && summaryRow("Локация", [branch.name, branch.address].filter(Boolean).join(" · ")),
      service && step !== "service" && summaryRow("Услуга", serviceName(service),
        !locked.service_id && (() => classicServices(back)), "Изменить услугу"),
      performer && step !== "performer" && summaryRow("Специалист", performer.name,
        !locked.performer_id && (() => classicPerformers(back, !!service)), "Изменить специалиста")
    ].filter(Boolean);
    return rows.length && node("aside", {class: "booking-side-summary booking-visit"}, [
      node("div", {class: "booking-summary"}, rows)
    ]);
  }

  function matching({ignoreService = false, ignorePerformer = false} = {}) {
    return offers.filter(offer => (groupMode || offer.service.service_type !== "group") && (!branch || offer.branch.id === branch.id)
      && (ignoreService || !service || offer.service.id === service.id)
      && (ignorePerformer || !performer || performer.id === "any" || offer.performer.id === performer.id));
  }

  function selectBranch() {
    const rows = conditional && groupMode ? groupBranches() : entity(offers, "branch");
    const previous = conditional && groupMode && groupKind === "mixed" ? groupBack : null;
    if (conditional && groupMode && !rows.length) {
      return show("branch", t("Расписание занятий"),
        node("p", {role: "status"}, [t("Расписание сейчас недоступно.")]), previous);
    }

    show("branch", t("Выберите локацию"), rows.length ? rows.map(row =>
      choice(row.name, row.address, "pin", () => {
        branch = row;
        date = today(row.time_zone);
        selected = [];
        if (!matching().length) { service = null; performer = null; }
        next();
      })) : node("p", {class: "booking-muted"}, [t("Сейчас нет доступных услуг.")]), previous);
  }

  function groupBranches() {
    const ids = config.group_branch_ids;
    return entity(offers, "branch").filter(row => !Array.isArray(ids) || ids.includes(row.id));
  }

  function modeSwitch() {
    if (!groups || scenario === "group_schedule" || root.dataset.mode === "groups") return null;
    return node("div", {class: "booking-actions", "aria-label": t("Вид записи")},
      [[false, t("Услуги")], [true, t("Групповые занятия")]].map(([value, label]) =>
        action(label, () => {
          groupMode = value;
          selected = [];
          service = null;
          performer = null;
          next();
        }, {"aria-pressed": groupMode === value ? "true" : "false"})));
  }

  function selectService(back = selectBranch) {
    const rows = entity(matching({ignoreService: true}), "service");
    const cards = rows.map(row => {
      const related = matching({ignoreService: true}).filter(offer => offer.service.id === row.id);
      const from = related.reduce((low, offer) => offer.price_minor < low.price_minor ? offer : low);
      const prefix = related.every(offer => offer.price_minor === from.price_minor) ? "" : t("от ");
      const shown = row.price_max_minor != null && !performer ? money(row.price_min_minor, "RUB") + "–" + money(row.price_max_minor, "RUB") : prefix + price(from);
      return classicRow(row, "service", groupMode ? shown : row.duration_minutes + t(" мин, ") + shown, "service", () => {
        service = row;
        selected = [];
        next("service");
      }, []);
    });
    show("service", groupMode ? t("Выберите занятие") : t("Выберите услугу"),
      [modeSwitch(), ...cards], back);
  }

  function selectPerformer(back = selectService) {
    const rows = entity(matching({ignorePerformer: true}), "performer");
    const buttons = rows.map(row => classicRow(row, "performer", "", "person", () => {
      performer = row;
      selected = [];
      next("performer");
    }, []));
    if (!booking.specific) buttons.unshift(choice(t("Любой специалист"), null, "person", () => {
      performer = {id: "any", name: t("Любой специалист")};
      selected = [];
      next("performer");
    }));
    show("performer", t("Выберите специалиста"), buttons, back);
  }

  function menu() {
    show("menu", branch.name, [
      modeSwitch(),
      choice(t("Услуга"), serviceName(service), "service", () => selectService(menu)),
      choice(t("Специалист"), performer?.name, "person", () => selectPerformer(menu)),
      choice(t("Дата и время"), date && dateLabel(date), "calendar", () => {
        if (service) availability();
        else selectService(menu);
      })
    ], selectBranch);
  }

  function next(changed) {
    if (!modeChosen) return chooseBookingKind();
    if (conditional && groupMode) {
      const rows = groupBranches();
      if (!branch && rows.length === 1) branch = rows[0];
      return branch ? groupSchedule() : selectBranch();
    }
    if (classic) return classicNext();
    if (individual) return individualNext();
    if (!branch) return selectBranch();
    if (groupMode) return service ? availability() : selectService();
    if (scenario === "time_first" && !datePicked) return selectDate();
    if (scenario === "free_order" && !(service && performer) && changed !== "time") return menu();
    if (scenario === "performer_first" && !performer) return selectPerformer(selectBranch);
    if (!service) return selectService(scenario === "performer_first" ? () => selectPerformer(selectBranch) : selectBranch);
    if (!performer) return selectPerformer();
    return availability();
  }

  function chooseBookingKind() {
    show("booking-kind", t("Выберите вид записи"), [
      choice(t("Индивидуально"), null, "person", () => { modeChosen = true; groupMode = false; next(); }),
      choice(t("Групповые занятия"), null, "calendar", () => {
        modeChosen = true;
        groupMode = config.groups;
        if (branch && !groupBranches().some(row => row.id === branch.id) && !locked.branch_id && !preset.branch_id) branch = null;
        if (groupMode) next();
        else show("availability", t("Групповые занятия"), node("p", {}, [t("Расписание сейчас недоступно.")]), chooseBookingKind);
      })
    ]);
  }

  function groupBack() {
    selected = [];
    date = null;
    groupWeek = null;
    groupDay = null;
    branch = lookup("branch", locked.branch_id || preset.branch_id);
    service = lookup("service", locked.service_id || preset.service_id);
    performer = lookup("performer", locked.performer_id || preset.performer_id);
    individualTime = null;
    weekStart = null;
    if (groupKind === "mixed") { modeChosen = false; return next(); }
    return selectBranch();
  }

  async function groupSchedule(focusKey) {
    if (!config.groups) return show("availability", t("Групповые занятия"),
      node("p", {}, [t("Расписание сейчас недоступно.")]), groupBack);
    const query = new URLSearchParams({view: "groups", branch_id: branch.id});
    if (date) query.set("date", date);
    const outlet = renderGroupWeek(node("p", {role: "status"}, [t("Загружаем расписание…")]), focusKey);
    calendarRequest?.abort();
    const request = new AbortController();
    calendarRequest = request;
    try {
      const result = await api("/availability?" + query, null, null, request.signal);
      if (request.signal.aborted) return;
      groupWeek = result;
      date = result.first;
      if (preset.session_id && !selected.length && !groupPresetUsed) {
        groupPresetUsed = true;
        const row = result.sessions.find(item => item.session_id === preset.session_id && item.remaining > 0 && item.booking_mode !== "phone");
        if (row) {
          selected = [{...row, seats: 1}];
          service = lookup("service", row.service_id);
          return contacts();
        }
      }
      renderGroupWeek();
    } catch (error) {
      if (request.signal.aborted) return;
      outlet.removeAttribute("aria-busy");
      outlet.replaceChildren(calendarError(() => groupSchedule(focusKey)));
    }
  }

  function bookingTotal(primary) {
    return node("div", {class: "booking-total"}, [
      node("div", {class: "booking-total-line"}, [
        node("span", {}, [t("Итого")]),
        node("strong", {}, [money(selectionTotal(), trialPrice() == null ? selected[0].currency : "RUB"),
          selectionTotal(true) > selectionTotal() && "–" + money(selectionTotal(true), selected[0].currency)])
      ]),
      primary
    ]);
  }

  function renderGroupWeek(message, focusKey) {
    let panel = stage.querySelector("[data-group-calendar]");
    if (!panel) {
      panel = node("div", {"data-group-calendar": ""});
      show("availability", t("Расписание занятий"), panel,
        groupKind === "mixed" || (groupBranches().length > 1 && !(locked.branch_id || preset.branch_id)) ? groupBack : null);
    }

    const focused = panel.contains(document.activeElement) ? document.activeElement.dataset.calendarKey : focusKey;
    let navigation;
    let grid;
    if (groupWeek) {
      const {today: first, max_date: last, sessions, first: start} = groupWeek;
      const days = Array.from({length: 7}, (_, index) => {
        const day = addDays(start, index);
        return {date: day, selectable: day >= first && day <= last,
          available: sessions.some(row => row.local_date === day)};
      });
      navigation = weekNavigation({today: first, last_date: last, week_start: start, date: groupDay, days},
        (offset, key) => {
          date = offset < 0 && addDays(start, offset) < first ? first : addDays(start, offset);
          groupDay = null;
          groupSchedule(key);
        },
        (day, event) => {
          groupDay = groupDay === day ? null : day;
          if (panel.querySelector('[aria-busy="true"]')) {
            date = start;
            return groupSchedule(day);
          }
          renderGroupWeek(null, day);
          if (conditional.group_layout === "list" && event.detail > 0) {
            panel.querySelector(`[data-group-day="${day}"]`)?.scrollIntoView({block: "nearest"});
          }
        }, true);
      const visibleDays = groupDay && conditional.group_layout !== "list" ? days.filter(day => day.date === groupDay) : days;
      grid = node("div", {class: "booking-stack"}, visibleDays.filter(day => day.available).map(day =>
        node("section", {class: "booking-group-day", tabindex: "-1", "data-group-day": day.date}, [
          node("h3", {}, [dateLabel(day.date)]),
          sessions.filter(row => row.local_date === day.date).map(groupClass)
        ])));
      if (!grid.childElementCount) grid.append(node("p", {role: "status"}, [
        t(!sessions.length ? "На этой неделе занятий нет." : "Занятий нет")
      ]));
    }
    const outlet = node("div", {class: "booking-calendar-results", "aria-busy": message ? "true" : null}, [message || grid]);
    panel.replaceChildren(...[
      navigation, outlet,
      selected.length > 0 && bookingTotal(action(t("Продолжить"), contacts, {class: "booking-button booking-primary"}))
    ].filter(Boolean));
    focusCalendar(focused);
    return outlet;
  }

  function groupClass(row) {
    const picked = selected.find(item => item.session_id === row.session_id);
    if (row.booking_mode === "phone") {
      const phoneLink = aboutDialog?.querySelector('a[href^="tel:"]');
      const contact = phoneLink?.cloneNode(true) || content.theme.contacts;
      return node("div", {class: "booking-summary"}, [
        node("strong", {}, [localTime(row) + " " + (serviceName(lookup("service", row.service_id), row.service_name))]),
        node("p", {}, [row.performer_name + t(" Запись по телефону")]),
        contact && node("p", {}, [contact])
      ]);
    }
    const anchor = selected[0];
    const compatible = !anchor || (anchor.service_id === row.service_id && anchor.performer_id === row.performer_id);
    const button = choice(localTime(row) + " " + (serviceName(lookup("service", row.service_id), row.service_name)),
      row.performer_name + " " + (row.remaining > 0 ? t("Мест: ") + row.remaining + " " + price(row) : t("Мест нет")), "calendar", () => {
        setStatus("");
        if (picked) selected = selected.filter(item => item !== picked);
        else selected = [...selected, {...row, seats: 1}];
        service = selected.length ? lookup("service", selected[0].service_id) : null;
        renderGroupWeek();
        stage.querySelector(`[data-group-session="${row.session_id}"] button`)?.focus({preventScroll: true});
      }, {disabled: !picked && (row.remaining < 1 || !compatible || selected.length >= conditional.max_dates),
        "aria-pressed": picked ? "true" : "false"});
    let seats;
    if (picked && row.remaining > 0 && conditional.max_seats > 1) {
      seats = document.getElementById("booking-seat-picker").content.firstElementChild.cloneNode(true);
      const id = "booking-seats-" + row.session_id;
      const control = seats.querySelector(".work-filter-select");
      const trigger = seats.querySelector("[role=combobox]");
      const list = seats.querySelector("[role=listbox]");
      const label = seats.firstElementChild;
      label.id = id + "-label";
      control.id = id;
      list.id = id + "-content";
      trigger.setAttribute("aria-labelledby", label.id);
      trigger.setAttribute("aria-controls", list.id);
      list.setAttribute("aria-labelledby", label.id);
      list.querySelectorAll("[tabindex][aria-hidden=true]").forEach(node => node.remove());
      const sample = list.querySelector("[role=option]");
      const parent = sample.parentElement;
      sample.remove();
      for (let count = 1; count <= Math.min(conditional.max_seats, row.remaining); count++) {
        const option = sample.cloneNode(true);
        const input = option.querySelector("input");
        input.name = id;
        input.value = String(count);
        option.dataset.filterSelectOption = option.dataset.value = String(count);
        option.lastElementChild.textContent = String(count);
        parent.append(option);
      }
      const sync = bindSelect(seats, value => {
        picked.seats = Number(value);
        renderGroupWeek();
        document.getElementById(id)?.querySelector("[role=combobox]")?.focus({preventScroll: true});
      });
      sync(String(picked.seats));
    }
    return node("div", {class: "booking-stack", "data-group-session": row.session_id}, [button, seats]);
  }

  function trialPrice() {
    return service?.trial_enabled && trialServiceId === service.id ? service.trial_price_minor : null;
  }

  function selectionTotal(maximum = false) {
    return selected.reduce((sum, item) => sum + (trialPrice() ?? (maximum ? ceiling(item) : null) ?? item.price_minor) * (item.seats || 1), 0);
  }

  function paymentPolicy() {
    return config.prepayment?.find(policy => policy.service_id === service?.id && selectionTotal(true) > 0);
  }

  function individualValues() {
    return {service, performer, time: individualTime};
  }

  function individualNext() {
    if (!branch) return individualBranches();
    if (individual.performer_mode === "auto_any" && !performer) performer = anyPerson();
    const missing = individualOrder.filter(step => !individualValues()[step]);
    if (missing.length === 0) return individualOptions();
    if (individual.format === "menu") return individualMenu();
    individualStep(missing[0]);
  }

  function individualBranches(back) {
    const rows = entity(offers, "branch");
    const select = row => {
      if (row.id === branch?.id && back) return back();
      const changed = !!branch;
      branch = row;
      date = null;
      weekStart = null;
      individualTime = null;
      selected = [];
      if (service && !matching({ignorePerformer: true}).length) service = null;
      if (performer && !matching({ignoreService: true}).length) performer = null;
      if (!matching().length) {
        if (locked.performer_id) service = null;
        else performer = null;
      }
      if (changed) setStatus(t("Адрес изменён. Проверьте доступные услуги, специалистов и время."));
      individualNext();
    };
    if (!rows.length) {
      return show("branch", t("Выберите локацию"), node("p", {role: "status"},
        [t("Сейчас нет услуг для онлайн-записи.")]), back);
    }

    const toggle = node("div", {class: "booking-actions"});
    const hasMap = rows.length > 1 && rows.every(row => config.locations?.[row.id]);
    const toggleTo = view => {
      branchView = view;
      individualBranches(back);
    };
    if (hasMap) {
      toggle.append(action(t("Список"), () => toggleTo("list"), {"aria-pressed": branchView === "list" ? "true" : "false"}),
        action(t("Карта"), () => toggleTo("map"), {"aria-pressed": branchView === "map" ? "true" : "false"}));
    }

    const list = rows.map(row =>
      choice(row.name, [row.address, row.time_zone].filter(Boolean).join(" "), "pin", () => select(row)));
    const map = hasMap && branchView === "map" && branchMap(rows, select, () => {
      toggleTo("list");
      setStatus(t("Не удалось загрузить карту. Выберите локацию из списка."));
    });
    show("branch", t("Выберите локацию"), [toggle, ...(map ? [map] : list)], back);
  }

  function branchMap(rows, select, fallback) {
    const width = Math.min(560, Math.max(220, Math.floor(stage.clientWidth - 40)));
    const height = 240;
    const project = ({lat, lon}, scale) => {
      const sine = Math.sin(lat * Math.PI / 180);
      return {
        x: (lon + 180) * scale / 360,
        y: (0.5 - Math.log((1 + sine) / (1 - sine)) / (4 * Math.PI)) * scale
      };
    };
    let zoom = 15, points, left, top;
    for (; zoom >= 0; zoom -= 1) {
      points = rows.map(row => project(config.locations[row.id], 256 * 2 ** zoom));
      const xs = points.map(point => point.x);
      const ys = points.map(point => point.y);
      left = (Math.min(...xs) + Math.max(...xs) - width) / 2;
      top = (Math.min(...ys) + Math.max(...ys) - height) / 2;
      if (zoom === 0 || (Math.max(...xs) - Math.min(...xs) <= width - 80 &&
                         Math.max(...ys) - Math.min(...ys) <= height - 80)) break;
    }
    const position = (x, y) => "left:" + Math.floor(x) + "px;top:" + Math.floor(y) + "px";
    const map = node("div", {class: "booking-branch-map", style: "width:" + width + "px"});
    const tileCount = 2 ** zoom;

    for (let x = Math.floor(left / 256); x < (left + width) / 256; x += 1) {
      for (let y = Math.max(0, Math.floor(top / 256)); y < Math.min(tileCount, (top + height) / 256); y += 1) {
        const col = (x + tileCount) % tileCount;
        const tile = node("img", {alt: "", width: 256, height: 256, referrerpolicy: "origin",
          style: position(x * 256 - left, y * 256 - top)});
        tile.addEventListener("error", () => { if (map.isConnected) fallback(); }, {once: true});
        tile.src = "https://tile.openstreetmap.org/" + zoom + "/" + col + "/" + y + ".png";
        map.append(tile);
      }
    }

    rows.forEach((row, index) => {
      const point = points[index];
      const marker = action("", () => select(row), {
        class: "booking-map-marker", style: position(point.x - left, point.y - top),
        "aria-label": row.name + (row.address ? " " + row.address : ""), title: row.name
      });
      marker.append(icon("pin"));
      map.append(marker);
    });
    map.append(node("a", {class: "booking-map-credit", href: "https://www.openstreetmap.org/copyright",
      target: "_blank", rel: "noopener"}, ["© OpenStreetMap"]));
    return map;
  }

  function individualContext(back, withName = true) {
    return node("div", {class: "booking-context"}, [
      ((branch.address && branch.name !== branch.address) || withName) && node("span", {}, [branch.address || branch.name]),
      config.restricted && node("span", {}, [t("Выбор ограничен этой ссылкой")]),
      !locked.branch_id && entity(offers, "branch").length > 1 &&
        action(t("Изменить адрес"), () => individualBranches(back))
    ]);
  }

  function individualFixed(step) {
    return locked[step + "_id"] || (step === "performer" && individual.performer_mode === "auto_any");
  }

  function individualMenu() {
    const values = individualValues();
    show("menu", branch.name, [
      individualContext(individualMenu, false),
      ...individualOrder.map(step => {
        const value = values[step];
        const description = step === "time"
          ? value && dateLabel(date) + " " + localTime({starts_at: value.start})
          : (step === "service" ? serviceName(value) : value?.name);
        return individualFixed(step)
          ? node("p", {class: "booking-muted"}, [description])
          : choice(t(individual.labels[step]), description, {service: "service", performer: "person", time: "calendar"}[step],
              () => individualStep(step, true));
      })
    ]);
  }

  function individualStep(step, edit = false) {
    individualEdit = edit;
    if (step === "time") return classicWeek();
    return individualList(step);
  }

  function individualBack(step) {
    if (individual.format === "menu") return individualMenu;
    const previous = individualOrder.slice(0, individualOrder.indexOf(step))
      .reverse().find(key => !individualFixed(key));
    if (previous) return () => individualStep(previous);
    if (!locked.branch_id && entity(offers, "branch").length > 1) return () => individualBranches();
    return null;
  }

  function anyPerson() {
    return {id: "any", name: t("Любой специалист")};
  }

  function excludedFromAny(id) {
    return individual.excluded_any_ids.includes(id) ||
      (individual.excluded_any_by_branch?.[branch.id] || []).includes(id);
  }

  function individualList(step) {
    const people = step === "performer";
    const available = matching({ignoreService: !people, ignorePerformer: people})
      .filter(offer => people || performer?.id !== "any" || !excludedFromAny(offer.performer.id))
      .filter(offer => individualEdit || !individualTime || individualTime.options.some(option =>
        option.service_id === offer.service.id && option.performer_id === offer.performer.id));
    const rows = entity(available, step);

    const choose = row => {
      if (people) performer = row; else service = row;
      selected = [];
      if (individualTime && !matchingTime().length) {
        individualTime = null;
        setStatus(t("Выбранные условия несовместимы с прежним временем. Выберите другой час."));
      }
      individualNext();
    };
    const nearby = node("div");
    const render = row => {
      const related = available.filter(offer => offer[step].id === row.id);
      const terms = classicTerms(related, !people && !performer ? row : null);
      const description = people ? row[individual.performer_caption || "specialization"] : null;
      const title = [description, (!people || service) && terms].filter(Boolean).join(" ");
      const entry = classicRow(row, step, title, people ? "person" : "service", () => choose(row),
        [node("p", {}, [terms])]);
      if (people && individual.format === "menu" && individual.nearby) {
        const hours = node("div", {class: "booking-actions booking-nearby"});
        const fill = () => hours.replaceChildren(...(nearby.starts?.[row.id] || []).map(start => {
          const day = new Intl.DateTimeFormat("sv-SE", {timeZone: branch.time_zone}).format(new Date(start));
          return action((day === today(branch.time_zone) ? "" : dateLabel(day) + " ") + localTime({starts_at: start}), () => {
            performer = row;
            individualTime = null;
            selected = [];
            goToIndividualTime(start);
          });
        }));
        nearby.addEventListener("times", fill);
        fill();
        entry.append(hours);
      }
      return entry;
    };
    const any = people && individual.performer_mode !== "hide_any" && !individualFixed("performer") &&
      available.some(offer => !excludedFromAny(offer.performer.id)) &&
      choice(t("Любой специалист"), t("Показать всё свободное время"), "person", () => choose(anyPerson()));
    const category = row => available.find(offer => offer.service.id === row.id).category?.name || t("Услуги");
    show(step, t(individual.labels[step]), [
      individualContext(() => individualList(step)),
      any,
      ...(rows.length ? classicList(rows, people ? t("Поиск специалиста") : t("Поиск услуги"), render, people ? null : category, !people) :
        [node("p", {role: "status"}, [t("Подходящих вариантов нет.")])])
    ], individualBack(step));

    if (people && individual.format === "menu" && individual.nearby && rows.length) {
      const query = new URLSearchParams({view: "nearby", branch_id: branch.id});
      if (service) query.set("service_id", service.id);
      const request = new AbortController();
      calendarRequest = request;
      api("/availability?" + query, null, null, request.signal).then(result => {
        if (request.signal.aborted) return;
        nearby.starts = result;
        nearby.dispatchEvent(new Event("times"));
      }).catch(() => { /* The full calendar remains available. */ });
    }
  }

  function matchingTime() {
    return individualTime.options.filter(row =>
      (!service || row.service_id === service.id) &&
      (!performer || (performer.id === "any"
        ? !excludedFromAny(row.performer_id)
        : row.performer_id === performer.id)));
  }

  function individualOptions() {
    if (!individualTime.quoted) return classicTime(individualTime.start);
    const options = matchingTime();
    const choose = row => {
      setStatus("");
      selected = [row];
      contacts();
    };
    if (options.length === 1 && !individualTime.reconfirm) return choose(options[0]);
    show("options", t("Варианты на ") + localTime({starts_at: individualTime.start}), options.map(row =>
      choice(row.performer_name + " " + price(row), row.duration_minutes + t(" мин, ") +
        (branch.address || branch.name), "person", () => choose(row))), classicWeek);
  }

  function goToIndividualTime(start) {
    const first = today(branch.time_zone);
    const day = new Intl.DateTimeFormat("sv-SE", {timeZone: branch.time_zone}).format(new Date(start));
    const elapsed = Math.round((Date.parse(day) - Date.parse(first)) / 86400000);
    if (elapsed < 0 || elapsed > branch.booking_horizon_days) {
      setStatus(t("Время по ссылке уже недоступно. Выберите другое."));
      return individualNext();
    }
    weekStart = addDays(first, Math.floor(elapsed / 7) * 7);
    date = day;
    return classicTime(start);
  }

  function compactOffers(data) {
    const index = rows => new Map(rows.map(row => [row.id, row]));
    const branches = index(data.branches);
    const categories = index(data.categories);
    const services = index(data.services);
    const performers = index(data.performers);
    return data.offers.map(([branch, category, service, performer, duration, amount, currency, inherits_price]) => ({
      branch: branches.get(branch), category: categories.get(category), service: services.get(service),
      performer: performers.get(performer), duration_minutes: duration, price_minor: amount, currency, inherits_price
    }));
  }

  function classicHome() {
    show("classic", t("С чего начать?"), offers.length ? node("div", {class: "booking-paths"},
      [["service", "Выбрать услугу"], ["performer", "Выбрать специалиста"]].map(([path, label]) =>
        choice(t(label), null, path === "service" ? "service" : "person", () => {
          classicPath = path;
          service = null;
          performer = null;
          classicNext();
        }, {class: "booking-choice booking-path"}))) :
      node("p", {class: "booking-muted"}, [t("Сейчас нет услуг для онлайн-записи.")]));
  }

  function classicNext() {
    if (!offers.length || (!classicPath && !service && !performer)) return classicHome();
    if (!branch) return classicBranch(null);
    if (!service && (performer || classicPath === "service")) {
      return classicServices(performer ? () => classicPerformers(classicHome, false) : classicHome);
    }
    if (!performer) return classicPerformers(service ? () => classicServices(classicHome) : classicHome, !!service);
    return classicWeek();
  }

  function classicBranch(step) {
    const rows = entity(branch ? offers : matching(), "branch");
    const back = {
      contact: contacts, options: classicWeek, availability: classicWeek,
      service: () => classicServices(classicHome),
      performer: () => classicPerformers(classicHome, !!service)
    }[step] || classicHome;
    show("branch", t("Выберите локацию"), rows.map(row =>
      choice(row.name, [row.address, row.time_zone].filter(Boolean).join(" "), "pin", () => {
        const changed = branch && branch.id !== row.id;
        if (branch?.id === row.id && step) return back();
        branch = row;
        date = null;
        weekStart = null;
        selected = [];
        if (changed) {
          if (performer?.id !== "any" && !matching({ignoreService: true}).length) performer = null;
          if (!matching({ignorePerformer: true}).length) service = null;
          if (!matching().length) {
            if (classicPath === "performer") service = null; else performer = null;
          }
          setStatus(t("Адрес изменён. Проверьте доступные услуги, специалистов и время."));
        }
        classicNext();
      }, {"aria-pressed": row.id === branch?.id ? "true" : "false"})), back);
  }

  function classicDetails(title, type, id, body, choose, trigger) {
    track("details");
    const dialog = node("dialog", {class: "booking-dialog", "aria-labelledby": "booking-detail-title"});
    const description = node("div", {"aria-live": "polite"});
    const loadDescription = async () => {
      description.textContent = "";
      try {
        const data = await api("/catalog?" + new URLSearchParams({detail: type, id, branch_id: branch.id}));
        if (data.description_html) description.innerHTML = data.description_html;
        else if (data.public_description) description.append(node("p", {}, [data.public_description]));
        if (type === "performer" && data.photo_available) {
          const photo = staffPhoto(id, "booking-performer-photo", title);
          photo.addEventListener("error", () => photo.remove(), {once: true});
          description.prepend(photo);
        }
        if (type === "service") {
          const gallery = data.gallery?.length ? data.gallery : data.photo_data ? [{data: data.photo_data}] : [];
          for (const photo of gallery) description.append(node("img", {src: photo.data, alt: title, class: "booking-service-photo", loading: "lazy"}));
          if (data.preparation) description.append(node("p", {}, [data.preparation]));
          const labels = {online: t("Онлайн"), onsite: t("На месте"), pass: t("Абонемент")};
          const modes = (data.payment_modes || []).map(mode => labels[mode]).filter(Boolean);
          if (modes.length) description.append(node("p", {}, [t("Оплата") + " · " + modes.join(", ")]));
        }
      } catch {
        description.append(action(t("Повторить загрузку описания"), loadDescription));
      }
    };
    dialog.append(node("h3", {id: "booking-detail-title"}, [title]), description, ...body,
      node("div", {class: "booking-actions"}, [
        action(t("Закрыть"), () => dialog.close(), {autofocus: true}),
        action(t("Выбрать"), () => { dialog.close(); choose(); }, {class: "booking-button booking-primary"})
      ]));
    dialog.addEventListener("close", () => {
      dialog.remove();
      if (trigger.isConnected) trigger.focus({preventScroll: true});
    });
    stage.append(dialog);
    dialog.showModal();
    loadDescription();
  }

  function staffPhoto(id, className, alt = "") {
    const url = new URL(root.dataset.api + "/staff-photo", location.origin);
    url.searchParams.set("id", id);
    url.searchParams.set("branch_id", branch.id);
    if (preview) {
      url.searchParams.set(preview.version ? "version" : "revision", preview.version || preview.revision);
      if (preview.target) url.searchParams.set("target", preview.target);
      if (preview.live) url.searchParams.set("live", preview.live);
    }
    return node("img", {src: url.href, alt, class: className, loading: "lazy", decoding: "async"});
  }

  function classicRow(row, type, subtitle, symbol, choose, body) {
    const name = type === "service" ? serviceName(row) : row.name;
    const label = type === "service" ? t("Подробнее об услуге") : t("Подробнее о специалисте");
    const info = action("", () => classicDetails(name, type, row.id, body, choose, info),
      {class: "booking-info", "aria-label": label + " " + name});
    info.append(icon("info"));
    const select = choice(name, subtitle, symbol, choose);
    if (type === "performer" && row.photo_available) {
      const holder = select.querySelector(".booking-choice-icon");
      const photo = staffPhoto(row.id, "booking-performer-avatar");
      photo.addEventListener("load", () => {
        if (photo.naturalWidth) {
          photo.classList.add("ready");
          holder.replaceChildren(photo);
        }
      }, {once: true});
      photo.addEventListener("error", () => photo.remove(), {once: true});
      holder.append(photo);
    }
    return node("div", {class: "booking-choice-row"}, [select, info]);
  }

  function classicTerms(rows, definition = null) {
    const durations = rows.map(row => row.duration_minutes || row.service.duration_minutes);
    const min = Math.min(...durations);
    const max = Math.max(...durations);
    const currencies = unique(rows, "currency").map(row => row.currency);
    const prices = currencies.map(currency => {
      const values = rows.filter(row => row.currency === currency).map(row => row.price_minor);
      const range = currency === "RUB" && definition?.price_max_minor != null;
      const low = range ? definition.price_min_minor : Math.min(...values);
      const high = range ? definition.price_max_minor : Math.max(...rows.filter(row => row.currency === currency).map(row => ceiling(row) ?? row.price_minor));
      return low === high ? money(low, currency) : money(low, currency) + "–" + money(high, currency);
    });
    return (min === max ? min : min + "–" + max) + t(" мин, ") + prices.join(" / ");
  }

  function classicList(rows, label, render, grouping = null, alwaysSearch = false) {
    const list = node("div");
    const query = node("input", {type: "search"});
    const filter = node("label", {class: "booking-field"}, [label, query]);
    const more = action(t("Показать ещё"), () => appendPage(true), {class: "booking-button booking-more"});
    const empty = node("p", {role: "status"}, [t("Подходящих вариантов нет.")]);
    let page = 0;
    let lastGroup = null;
    let filtered = rows;
    let activeCategory = null;
    const categories = grouping ? [...new Set(rows.map(grouping))] : [];
    const categoryButtons = categories.length > 1 ? [null, ...categories].map(category =>
      action(category || t("Все услуги"), () => {
        query.value = "";
        activeCategory = category;
        filterRows();
      }, {class: "booking-button booking-category", "aria-pressed": category === activeCategory ? "true" : "false"})) : [];

    function appendPage(focus) {
      const slice = filtered.slice(page, page + 30);
      let first = null;
      for (const row of slice) {
        const category = grouping?.(row);
        if (category && !activeCategory && category !== lastGroup) list.append(node("h3", {}, [category]));
        lastGroup = category;
        const entry = render(row);
        first ||= entry.querySelector("button");
        list.append(entry);
      }
      page += slice.length;
      more.hidden = page >= filtered.length;
      if (focus) first?.focus();
    }

    function filterRows() {
      const text = query.value.trim().toLocaleLowerCase(locale);
      filtered = rows.filter(row => (!activeCategory || grouping(row) === activeCategory) &&
        serviceName(row).toLocaleLowerCase(locale).includes(text));
      categoryButtons.forEach((button, index) => {
        button.setAttribute("aria-pressed", (index === 0 ? !activeCategory : categories[index - 1] === activeCategory)
          ? "true" : "false");
      });
      page = 0;
      lastGroup = null;
      list.replaceChildren();
      if (!filtered.length) list.append(empty);
      appendPage(false);
    }

    query.addEventListener("input", () => {
      activeCategory = null;
      filterRows();
    });
    appendPage(false);
    return [
      (alwaysSearch || rows.length > 30 || categoryButtons.length > 0) && filter,
      categoryButtons.length > 0 &&
        node("div", {class: "booking-actions", role: "group", "aria-label": t("Категории услуг")}, categoryButtons),
      list, more
    ];
  }

  function classicServices(back) {
    const available = matching({ignoreService: true, ignorePerformer: classicPath !== "performer"});
    const rows = entity(available, "service");
    const category = row => available.find(offer => offer.service.id === row.id).category?.name || t("Услуги");
    const render = row => {
      const terms = classicTerms(available.filter(offer => offer.service.id === row.id), classicPath === "performer" ? null : row);
      const choose = () => {
        service = row;
        selected = [];
        if (classicPath !== "performer") performer = null;
        classicNext();
      };
      return classicRow(row, "service", terms, "service", choose, [node("p", {}, [terms])]);
    };

    show("service", t("Выберите услугу"), rows.length ? [
      performer && classicPath === "performer" && node("p", {class: "booking-muted"}, [performer.name]),
      ...classicList(rows, t("Поиск услуги"), render, category)
    ] : node("p", {}, [t("У этого специалиста нет доступных услуг.")]), back);
  }

  function classicPerformers(back, forService) {
    const available = matching({ignorePerformer: true, ignoreService: !forService});
    const rows = entity(available, "performer");
    const choose = row => {
      performer = row;
      if (!forService) service = null;
      selected = [];
      classicNext();
    };
    const render = row => {
      const related = available.filter(offer => offer.performer.id === row.id);
      const subtitle = [row.specialization, forService && classicTerms(related)].filter(Boolean).join(" ");
      return classicRow(row, "performer", subtitle, "person",
        () => choose(row),
        [subtitle && node("p", {}, [subtitle]),
          node("ul", {}, entity(related, "service").map(service => node("li", {}, [serviceName(service)])))]);
    };
    const any = forService && rows.length > 0 && !booking.specific && choice(t("Любой специалист"), t("Показать всё свободное время"),
      "person", () => choose({id: "any", name: t("Любой специалист")}));

    show("performer", t("Выберите специалиста"),
      rows.length ? [forService && service && node("p", {class: "booking-muted"}, [serviceName(service)]),
        any, ...classicList(rows, t("Поиск специалиста"), render)] :
        node("p", {}, [t("Нет доступных специалистов. Выберите другую услугу.")]), back);
  }

  function calendarBack() {
    if (individual) return individualBack("time")?.();
    return classicPath === "performer"
      ? classicServices(() => classicPerformers(classicHome, false))
      : classicPerformers(() => classicServices(classicHome), true);
  }

  function focusCalendar(key) {
    if (!key) return;
    const buttons = [...stage.querySelectorAll("[data-calendar-key]:enabled")];
    const target = buttons.find(button => button.dataset.calendarKey === key) ||
      buttons.find(button => button.getAttribute("aria-pressed") === "true") || buttons[0];
    target?.focus({preventScroll: true});
  }

  function weekNavigation(data, move, pick, group = false) {
    const month = new Intl.DateTimeFormat(locale, {month: "long", year: "numeric", timeZone: "UTC"});
    const weekday = new Intl.DateTimeFormat(locale, {weekday: "short", timeZone: "UTC"});
    const asDate = value => new Date(value + "T12:00:00Z");
    const start = data.days[0].date;
    const end = group ? data.days.filter(day => day.selectable).at(-1)?.date || start : data.days[6].date;
    const months = [...new Set([month.format(asDate(start)), month.format(asDate(end))])];
    const weekButton = (key, offset, label, disabled) => action(icon(key), () => move(offset, key), {
      class: "booking-button booking-quiet", disabled, "aria-label": t(label), "data-calendar-key": key
    });
    return node("div", {class: "booking-date"}, [
      node("div", {class: "booking-week-header"}, [
        node("strong", {}, [group ? dateLabel(start) + " – " + dateLabel(end) : months.join(" / ")]),
        weekButton("previous", -7, "Предыдущая неделя", data.week_start <= data.today),
        weekButton("next", 7, "Следующая неделя", addDays(data.week_start, 7) > data.last_date)
      ]),
      node("div", {class: "booking-days booking-classic-days", "aria-label": t("Дни недели")}, data.days.map(day => {
        const status = !day.selectable ? "Вне периода записи" : group ?
          (day.available ? "Есть занятия" : "Занятий нет") : (day.available ? "Есть время" : "Нет времени");
        const button = action("", event => pick(day.date, event), {
          disabled: !day.selectable,
          "aria-pressed": day.date === data.date ? "true" : "false",
          "aria-current": day.date === data.today ? "date" : null,
          "aria-label": dateLabel(day.date) + ", " + t(status),
          "data-calendar-key": day.date
        });
        button.append(node("small", {}, [weekday.format(asDate(day.date))]),
          node("strong", {}, [day.date.slice(-2)]),
          node("span", {class: "booking-day-dot", "aria-hidden": "true", hidden: !day.available}));
        return button;
      }))
    ]);
  }

  function calendarError(retry) {
    return node("div", {}, [
      node("p", {role: "alert"}, [t("Не удалось загрузить расписание.")]),
      action(t("Повторить"), retry)
    ]);
  }

  function classicSearch(view) {
    const search = new URLSearchParams({view, branch_id: branch.id});
    if (service) search.set("service_id", service.id);
    if (performer || classic) search.set("performer_id", performer?.id || "any");
    if (weekStart) search.set("week_start", weekStart);
    if (date) search.set("date", date);
    return search;
  }

  async function classicCalendar(search, render, retry, focusKey) {
    const isWeek = search.get("view") === "week";
    const context = [branch.id, service?.id, performer?.id].join(":");
    let panel = stage.querySelector("[data-individual-calendar]");
    if (!isWeek || panel?.dataset.individualCalendar !== context) {
      const header = individual && [
        node("p", {class: "booking-muted booking-calendar-caption"}, [
          [serviceName(service), performer?.name].filter(Boolean).join(" ")
        ]), individualContext(classicWeek)
      ];
      panel = node("div", {"data-individual-calendar": isWeek ? context : null}, [
        node("div", {"data-calendar-navigation": ""}),
        node("div", {class: "booking-calendar-results"})
      ]);
      show("availability", t(individual?.labels.time || "Выберите дату и время"), [header, panel],
        individual ? individualBack("time") : calendarBack);
    }

    const navigation = panel.querySelector("[data-calendar-navigation]");
    const outlet = panel.querySelector(".booking-calendar-results");
    const updateNavigation = (data, fallbackFocus) => {
      const focused = navigation.contains(document.activeElement) ? document.activeElement.dataset.calendarKey : fallbackFocus;
      navigation.replaceChildren(classicNavigation(data));
      focusCalendar(focused);
    };
    if (isWeek && calendarData?.context === context) updateNavigation({...calendarData.data, date}, focusKey);
    outlet.setAttribute("aria-busy", "true");
    outlet.replaceChildren(node("p", {role: "status"}, [t("Загружаем расписание…")]));
    calendarRequest?.abort();
    const request = new AbortController();
    calendarRequest = request;
    try {
      const data = await api("/availability?" + search, null, null, request.signal);
      if (request.signal.aborted) return;
      if (isWeek) {
        date = data.date;
        weekStart = data.week_start;
        calendarData = {context, data};
        updateNavigation(data);
      }
      outlet.removeAttribute("aria-busy");
      await render(data, outlet);
    } catch (error) {
      if (request.signal.aborted) return;
      outlet.removeAttribute("aria-busy");
      outlet.replaceChildren(calendarError(retry));
    }
  }

  function classicNavigation(data) {
    return weekNavigation(data, (offset, key) => {
      weekStart = addDays(data.week_start, offset);
      date = weekStart;
      selected = [];
      classicWeek(key);
    }, day => {
      weekStart = data.week_start;
      date = day;
      selected = [];
      classicWeek(day);
    });
  }

  function classicWeek(focusKey) {
    if (!branch || (!individual && !service)) return next();
    return classicCalendar(classicSearch("week"), (data, outlet) => {
      outlet.replaceChildren();
      if (data.times.length) outlet.append(node("p", {role: "status", class: "booking-muted"}, [
        (locale === "en" ? "Available times: " : "Свободное время, вариантов: ") + data.times.length
      ]));
      if (!data.times.length) outlet.append(node("p", {role: "status"}, [
        t(data.days.some(day => day.available) ?
          "На эту дату свободного времени нет." : "На этой неделе свободного времени нет.")
      ]));
      for (const [label, from, to] of [["Утро", 0, 12], ["День", 12, 18], ["Вечер", 18, 24]]) {
        const rows = data.times.filter(row => {
          const hour = Number(clock(row.starts_at, branch.time_zone).split(":")[0]);
          return hour >= from && hour < to;
        });
        if (rows.length) outlet.append(node("h3", {}, [t(label)]),
          node("div", {class: "booking-time-grid"}, rows.map(row =>
            action(localTime(row), () => classicTime(row.starts_at), {
              "aria-label": localTime(row) + (row.count > 1 ? t(", вариантов: ") + row.count : "")
            }))));
      }

    }, () => classicWeek(focusKey), focusKey);
  }

  function classicTime(starts, reconfirm = false) {
    optionStart = starts;
    const complete = !individual || (service && performer);
    const search = classicSearch(complete ? "time" : "matches");
    search.set("starts_at", starts);
    return classicCalendar(search, async ({options, form_version}) => {
      if (individual && form_version !== config.version) {
        return show("availability", t("Форма обновилась"), action(t("Открыть актуальную форму"), () => location.reload()));
      }
      if (form_version !== config.version) {
        const request = calendarRequest;
        const fresh = await api("", null, null, request?.signal);
        if (request?.signal.aborted) return;
        content = fresh.content;
        methods = fresh.available_login_methods;
        config.version = fresh.version;
        agreements = {};
      }
      const choose = row => {
        setStatus("");
        selected = [row];
        contacts();
      };
      if (!options.length) {
        setStatus(t("Это время уже недоступно. Выберите другое."));
        return classicWeek();
      }
      if (individual) {
        individualTime = {start: starts, options, reconfirm, quoted: complete};
        return individualNext();
      }
      if (options.length === 1 && !reconfirm) return choose(options[0]);
      show("options", t("Варианты на ") + localTime({starts_at: starts}), options.map(row =>
        choice(row.performer_name + " " + price(row),
          row.duration_minutes + t(" мин, до ") + clock(row.ends_at, branch.time_zone) + " " + (branch.address || branch.name),
          "person", () => choose(row))), classicWeek);
    }, () => classicTime(starts, reconfirm));
  }

  function searchParams(day) {
    return new URLSearchParams({
      date: day, branch_id: branch.id, service_id: service.id, performer_id: performer?.id || "any"
    });
  }

  function selectDate() {
    const field = node("input", {type: "date", value: date || today(branch.time_zone), min: today(branch.time_zone)});
    show("date", t("Выберите дату"), [
      node("label", {class: "booking-field"}, [t("Дата"), field]),
      node("div", {class: "booking-actions"}, [action(t("Продолжить"), () => {
        if (!field.value || !field.reportValidity()) return;
        date = field.value;
        datePicked = true;
        selectService(selectDate);
      }, {class: "booking-button booking-primary"})])
    ], selectBranch);
  }

  function datePicker() {
    const now = today(branch.time_zone);
    const monday = addDays(date, -((new Date(date + "T12:00:00Z").getUTCDay() + 6) % 7));
    const setDate = day => {
      date = day;
      if (!groupMode) selected = [];
      availability();
    };
    const days = Array.from({length: 7}, (_, index) => {
      const day = addDays(monday, index);
      return action(day.slice(-2), () => setDate(day), {
        disabled: day < now, "aria-pressed": day === date ? "true" : "false", "aria-label": dateLabel(day)
      });
    });
    const field = node("input", {type: "date", "aria-label": t("Дата"), value: date, min: now});
    field.addEventListener("change", () => { if (field.value >= now) setDate(field.value); });
    return node("div", {class: "booking-date"}, [
      node("div", {class: "booking-actions"}, [
        action("←", () => setDate(addDays(date, -7) < now ? now : addDays(date, -7)), {
          disabled: monday <= now, "aria-label": t("Предыдущая неделя")
        }),
        action("→", () => setDate(addDays(date, 7)), {"aria-label": t("Следующая неделя")}),
        node("label", {class: "booking-field"}, [field])
      ]),
      node("div", {class: "booking-days", "aria-label": t("Дни недели")}, days)
    ]);
  }

  const matchesPreset = row => groupMode ? row.session_id === preset.session_id :
    Date.parse(row.starts_at) === Date.parse(config.invitation?.starts_at || preset.starts_at);
  const performerName = row => lookup("performer", row.performer_id)?.name || t("Специалист");
  const localTime = row => clock(row.starts_at, branch.time_zone);

  function chooser(row) {
    const isSelected = selected.some(item => item.session_id === row.session_id);
    return choice(localTime(row) + " " + performerName(row), row.remaining > 0 ?
      t("Мест: ") + row.remaining + " " + price(row) : t("Мест нет"), "calendar", () => {
      selected = isSelected ? selected.filter(item => item.session_id !== row.session_id) : [...selected, row];
      renderAvailability();
    }, {disabled: row.remaining < 1, "aria-pressed": isSelected ? "true" : "false"});
  }

  function renderAvailability() {
    const items = [];
    if (choices.length === 0) items.push(node("p", {class: "booking-muted"}, [t("На эту дату свободного времени нет.")]));

    if (groupMode) {
      items.push(...choices.map(chooser));
      if (selected.length) items.push(action(t("Продолжить: ") + selected.length, contacts, {class: "booking-button booking-primary"}));
    } else {
      const byTime = (!performer || performer.id === "any") ? unique(choices, "starts_at") : choices;
      const periods = [[t("Утро"), 0, 12], [t("День"), 12, 18], [t("Вечер"), 18, 24]];
      for (const [label, from, to] of periods) {
        const rows = byTime.filter(row => {
          const hour = Number(localTime(row).split(":")[0]);
          return hour >= from && hour < to;
        });
        if (!rows.length) continue;
        items.push(node("h3", {}, [label]), node("div", {class: "booking-time-grid"}, rows.map(row =>
          action(localTime(row), () => { selected = [row]; contacts(); }))));
      }
    }
    show("availability", groupMode ? t("Расписание занятий") : t("Выберите время"),
      [datePicker(), ...items], groupMode ? selectService : (scenario === "free_order" ? menu : selectPerformer));
  }

  async function availability() {
    if (conditional && groupMode) return groupSchedule();
    if (quoted) return classicWeek();
    if (!date) date = today(branch.time_zone);
    show("availability", groupMode ? t("Расписание занятий") : t("Выберите время"), [datePicker(),
      node("p", {role: "status"}, [t("Загружаем расписание…")])], selectService);
    const request = rendered;
    try {
      const data = await api("/availability?" + searchParams(date));
      if (request !== rendered) return;
      choices = (groupMode ? data.sessions : data.slots).sort((a, b) => a.starts_at.localeCompare(b.starts_at));
      renderAvailability();
    } catch (error) {
      if (request !== rendered) return;
      setStatus(errorText(error));
      show("availability", t("Расписание"), [datePicker(), action(t("Повторить"), availability)], selectService);
    }
  }

  function summaryRow(label, body, edit, editLabel) {
    return node("div", {class: "booking-summary-row"}, [
      node("div", {}, [node("dl", {}, [node("dt", {}, [t(label)]), node("dd", {}, [body])])]),
      edit && action(t(editLabel), edit, {class: "booking-button booking-quiet booking-edit"})
    ]);
  }

  function summary(editable = true) {
    const single = !groupMode;
    const first = selected[0];
    const zone = first.time_zone || branch.time_zone;
    const changeBranch = !locked.branch_id && entity(offers, "branch").length > 1;
    const edit = (step, fallback) => editable && single &&
      (individual ? !individualFixed(step) && (() => individualStep(step, true)) : classic && fallback);
    const dateTime = row => [
      visitTime(row.starts_at, row.time_zone || zone),
      row.ends_at && "–" + clock(row.ends_at, row.time_zone || zone)
    ].filter(Boolean).join("");
    const terms = row => {
      const duration = row.duration_minutes || (row.ends_at && (Date.parse(row.ends_at) - Date.parse(row.starts_at)) / 60000) ||
        service?.duration_minutes;
      return [duration && duration + t(" мин"), (trialPrice() == null ? price(row) : money(trialPrice(), "RUB")) + (row.seats > 1 ? " × " + row.seats : "")].filter(Boolean).join(" ");
    };

    return node("div", {class: "booking-visit"}, [
      node("div", {class: "booking-summary"}, [
        summaryRow(groupMode ? "Занятие" : "Услуга", serviceName(service, first.service_name || service?.name),
          edit("service", () => classicServices(contacts)), "Изменить услугу"),
        summaryRow("Специалист", first.performer_name || performerName(first),
          edit("performer", () => classicPerformers(contacts, true)), "Изменить специалиста"),
        summaryRow("Когда и где", [
          single && node("div", {}, [dateTime(first)]),
          node("div", {}, [[branch.name, branch.address].filter((value, i, all) => value && all.indexOf(value) === i).join(" ")]),
          single && node("small", {class: "booking-muted"}, [zone + " " + terms(first)])
        ], edit("time", classicWeek), "Изменить время"),
        editable && single && changeBranch && (classic || individual) &&
          action(t("Изменить адрес"), () => individual ? individualBranches(contacts) : classicBranch("contact"),
            {class: "booking-button booking-quiet booking-edit"}),
        !single && selected.map(row => node("div", {class: "booking-summary-row booking-summary-slot"}, [
          node("div", {}, [node("strong", {}, [dateTime(row)]), node("small", {class: "booking-muted"}, [terms(row)])]),
          editable && action(t("Убрать"), () => {
            selected = selected.filter(item => item.session_id !== row.session_id);
            if (selected.length) contacts(); else availability();
          }, {class: "booking-button booking-quiet booking-edit"})
        ]))
      ]),
      editable && first.cancellation_notice_minutes > 0 && node("p", {class: "booking-muted"}, [
        t("Отмена и перенос доступны не позднее чем за ") + first.cancellation_notice_minutes + t("мин.")
      ]),
      !editable && bookingTotal()
    ]);
  }

  function requests() {
    const trial = trialPrice() == null ? {} : {trial_price_minor: trialPrice()};
    return selected.map(row => groupMode ?
      {...trial, branch_id: branch.id, session_id: row.session_id, comment: details.comment, ...(row.seats > 1 ? {seats: row.seats} : {}), ...(row.offer_token ? {offer_token: row.offer_token} : {})} :
      {...trial, branch_id: branch.id, service_id: service.id, performer_id: row.performer_id,
        starts_at: row.starts_at, comment: details.comment, ...(quoted ? {offer_token: row.offer_token} : {})});
  }

  function receipt(visits) {
    const totals = new Map();
    const rows = visits.map(visit => {
      const [min, max] = totals.get(visit.currency) || [0, 0];
      totals.set(visit.currency, [min + visit.price_minor, max + (visit.price_ceiling_minor == null ? visit.price_minor : visit.price_ceiling_minor * visit.seats)]);
      const address = [visit.branch_name, visit.branch_address].filter((value, i, all) =>
        value && all.indexOf(value) === i).join(" ");
      return node("div", {class: "booking-summary"}, [
        summaryRow(visit.session_id ? "Занятие" : "Услуга", serviceName(visit, visit.service_name)),
        summaryRow("Специалист", visit.performer_name),
        summaryRow("Когда и где", [
          node("div", {}, [visitTime(visit.starts_at, visit.time_zone), "–", clock(visit.ends_at, visit.time_zone)]),
          node("div", {}, [address]),
          node("small", {class: "booking-muted"}, [
            (Date.parse(visit.ends_at) - Date.parse(visit.starts_at)) / 60000 + t(" мин"),
            visit.seats > 1 && " " + t("Мест: ") + visit.seats
          ])
        ])
      ]);
    });
    return node("div", {class: "booking-visit"}, [
      rows,
      node("div", {class: "booking-total-line"}, [
        node("span", {}, [t("Итого")]),
        node("strong", {}, [[...totals].map(([currency, [min, max]]) => min === max ? money(min, currency) : money(min, currency) + "–" + money(max, currency)).join(" / ")])
      ])
    ]);
  }

  function bookingSuccess(ids, visitSummary = null) {
    if (preview) {
      show("success", t("Демонстрационная запись подтверждена"), [
        visitSummary, action(t("Начать заново"), () => location.reload())
      ]);
      return;
    }
    publishConfirmation(ids);
    dirty = false;
    trialServiceId = null;
    notifyParent("ritmica:dirty", {value: false, language: locale});
    details = {name: "", phone: "", email: "", comment: ""};
    emailVerified = false;
    emailAttempt = null;
    show("success", t("Запись подтверждена"), [visitSummary, node("p", {class: "booking-result-number"}, [
      ids.length === 1 ? t("Номер записи: ") + ids[0] : t("Номера записей: ") + ids.join(", ")
    ]), action(t("Мои записи"), () => {
      historyBack = newBooking;
      history();
    }, {class: "booking-button booking-primary"})]);
  }

  function newBooking() {
    agreements = {};
    service = null;
    performer = null;
    modeChosen = groupKind !== "mixed" || root.dataset.mode === "groups";
    groupMode = groupKind === "group" || (groupKind === "mixed" && modeChosen) || groups && (scenario === "group_schedule" || root.dataset.mode === "groups");
    datePicked = false;
    date = branch && today(branch.time_zone);
    selected = [];
    command = null;
    classicPath = null;
    individualTime = null;
    weekStart = null;
    next();
  }

  async function history() {
    setStatus("");
    if (!token) return historyLogin();

    show("history", t("Мои записи"), node("p", {role: "status"}, [t("Загружаем записи…")]), historyBack);
    const request = rendered;
    try {
      const visits = await api("/bookings");
      if (request === rendered) renderHistory(visits);
    } catch (error) {
      if (request !== rendered) return;
      if (["not_found", "expired"].includes(error.error)) {
        identity = null;
        setToken(null);
        historyLogin();
      } else if (error.error === "contact_required") {
        historyLogin();
      } else {
        show("history", t("Мои записи"), action(t("Повторить загрузку"), history), historyBack);
        setStatus(errorText(error));
      }
    }
  }

  function historyLogin() {
    const signIn = methods.filter(method => method !== "guest");
    const phone = signIn.some(method => method === "call" || method === "sms");
    show("history-login", t("Мои записи"), [
      node("p", {}, [t("Подтвердите контакт, чтобы посмотреть свои записи.")]),
      phone && input("phone", t("Телефон"), {type: "tel", autocomplete: "tel", maxlength: 40}),
      signIn.length ? node("div", {class: "booking-actions"}, signIn.map(method =>
        action(providers[method], event => pending(event.currentTarget, () =>
          login(method, {back: historyLogin, done: history, forHistory: true})))))
        : node("p", {class: "booking-muted"}, [t("Вход сейчас недоступен. Свяжитесь со студией.")])
    ], historyBack);
  }

  function visitTime(value, zone) {
    return new Intl.DateTimeFormat(locale, {
      dateStyle: "long", timeStyle: "short", hourCycle: "h23", timeZone: zone
    }).format(new Date(value));
  }

  function renderHistory(visits) {
    const statuses = {
      confirmed: t("Подтверждена"), cancelled: t("Отменена"), completed: t("Завершена"), no_show: t("Неявка")
    };
    show("history", t("Мои записи"), [
      action(t("Записаться"), newBooking, {class: "booking-button booking-primary"}),
      visits.length === 0 && node("p", {}, [t("У вас пока нет записей.")]),
      node("ul", {class: "booking-history"}, visits.map(visit => {
        const bookable = offers.some(offer => offer.branch.id === visit.branch_id && offer.service.id === visit.service_id);
        return node("li", {}, [
          node("strong", {}, [serviceName(lookup("service", visit.service_id), visit.service_name) || t("Запись №") + visit.id]),
          node("p", {}, [visitTime(visit.starts_at, visit.time_zone), " ", visit.branch_name]),
          node("p", {}, [visit.payment_hold ? t("Ожидает оплаты") : statuses[visit.status],
            visit.pass_status ? t(" Абонемент") : visit.price_minor > 0 && " " + money(visit.price_minor, visit.currency)]),
          visit.seats > 1 && node("p", {}, [t("Мест: ") + visit.seats]),
          visit.status === "confirmed" && !visit.payment_hold && !visit.can_reschedule &&
            visit.change_deadline && Date.parse(visit.change_deadline) <= Date.now() &&
            node("p", {class: "booking-muted"}, [t("Срок самостоятельного переноса истёк. Свяжитесь со студией.")]),
          node("div", {class: "booking-actions"}, [
            visit.can_reschedule && bookable && (visit.session_id ? config.groups && (!conditional || groupKind !== "individual") : groupKind !== "group") && action(t("Перенести"), () => rescheduleVisit(visit)),
            visit.can_cancel && action(t("Отменить"), () => cancelVisit(visit)),
            visit.payment_reference && action(t("Проверить оплату"), event =>
              pending(event.currentTarget, () => checkPayment(visit.payment_reference))),
            bookable && action(t("Записаться повторно"), event => pending(event.currentTarget, () => repeatVisit(visit)))
          ])
        ]);
      }))
    ], historyBack);
  }

  async function changeVisit(visit, operation, payload, message) {
    const fingerprint = JSON.stringify([visit.id, operation, payload]);
    if (visitCommand?.fingerprint !== fingerprint) {
      visitCommand = {fingerprint, key: crypto.randomUUID()};
    }
    const request = rendered;
    await api("/bookings/" + visit.id + "/" + operation, payload, visitCommand.key);
    visitCommand = null;
    if (request === rendered) {
      await history();
      if (currentStep === "history") setStatus(message);
    }
  }

  function cancelVisit(visit) {
    setStatus("");
    show("history-edit", t("Отменить запись?"), [
      node("p", {}, [serviceName(lookup("service", visit.service_id), visit.service_name), " ", visitTime(visit.starts_at, visit.time_zone)]),
      action(t("Подтвердить отмену"), event => pending(event.currentTarget, () =>
        changeVisit(visit, "cancel", {reason: "Отмена клиентом"}, t("Запись отменена."))),
      {class: "booking-button booking-primary"})
    ], history);
  }

  function rescheduleDate(visit) {
    const scheduled = new Intl.DateTimeFormat("sv-SE", {timeZone: visit.time_zone}).format(new Date(visit.starts_at));
    const current = today(visit.time_zone);
    return scheduled > current ? scheduled : current;
  }

  async function rescheduleVisit(visit, day = rescheduleDate(visit)) {
    const field = node("input", {type: "date", value: day, min: today(visit.time_zone)});
    field.addEventListener("change", () => { if (field.value && field.checkValidity()) rescheduleVisit(visit, field.value); });
    const dates = node("label", {class: "booking-field"}, [t("Новая дата"), field]);
    const options = node("div", {class: "booking-stack"}, [node("p", {role: "status"}, [t("Загружаем время…")])]);
    show("history-edit", t("Перенести запись"), [
      node("p", {}, [serviceName(lookup("service", visit.service_id), visit.service_name), " ", visit.branch_name]), dates, options
    ], history);
    setStatus("");
    const request = rendered;
    const search = new URLSearchParams({
      date: day, branch_id: visit.branch_id, service_id: visit.service_id, performer_id: "any"
    });

    const isGroup = !!visit.session_id;
    if (isGroup && conditional) search.set("view", "groups");

    try {
      const data = await api("/availability?" + search);
      if (request !== rendered) return;
      const slots = isGroup ? data.sessions.filter(row => row.booking_mode !== "phone" && row.remaining >= (visit.seats || 1) &&
        (!row.local_date || (row.local_date === day && row.service_id === visit.service_id))) : data.slots;
      const alternatives = slots.filter(row => isGroup
        ? row.session_id !== visit.session_id
        : Date.parse(row.starts_at) !== Date.parse(visit.starts_at) || row.performer_id !== visit.performer_id);
      options.replaceChildren(...(alternatives.length ? alternatives.map(row =>
        choice(clock(row.starts_at, visit.time_zone), performerName(row), "calendar", () => {
          const selection = isGroup ? {branch_id: visit.branch_id, session_id: row.session_id} : {
            branch_id: visit.branch_id, service_id: visit.service_id,
            performer_id: row.performer_id, starts_at: row.starts_at
          };
          show("history-edit", t("Подтвердить перенос?"), [
            node("p", {}, [visitTime(row.starts_at, visit.time_zone), " ", performerName(row)]),
            action(t("Подтвердить перенос"), event => pending(event.currentTarget, () =>
              changeVisit(visit, "reschedule", {selection}, t("Запись перенесена."))),
            {class: "booking-button booking-primary"})
          ], () => rescheduleVisit(visit, day));
        })) : [node("p", {}, [t("На эту дату свободного времени нет.")])]));
    } catch (error) {
      if (request !== rendered) return;
      options.replaceChildren(action(t("Повторить загрузку"), () => rescheduleVisit(visit, day)));
      setStatus(errorText(error));
    }
  }

  async function repeatVisit(visit) {
    track("repeat");
    const request = rendered;
    const result = await api("/bookings/" + visit.id + "/repeat");
    if (request !== rendered) return;
    agreements = {};
    branch = lookup("branch", result.branch_id);
    service = lookup("service", result.service_id);
    performer = null;
    modeChosen = true;
    groupMode = groupKind === "group" || !!visit.session_id && (groups || groupKind === "mixed");
    date = today(branch.time_zone);
    datePicked = false;
    selected = [];
    command = null;
    next();
  }

  async function checkPayment(reference) {
    if (preview) {
      bookingSuccess([], summary(false));
      return;
    }
    showPayment(await fetchPayment(reference));
  }

  async function fetchPayment(reference) {
    const response = await fetch("/payments/status/" + encodeURIComponent(reference), {
      headers: {"Accept": "application/json"}, cache: "no-store"
    });
    const result = await response.json();
    if (!response.ok || result.error) throw result;
    return result.data;
  }

  function showPayment(payment, checks = 0) {
    const reference = payment.payment_reference;
    if (payment.status === "succeeded" && payment.booking_ids?.length) {
      storage.remove(paymentKey);
      bookingSuccess(payment.booking_ids,
        payment.visits?.length ? receipt(payment.visits) : selected.length ? summary(false) : null);
      return;
    }
    storage.set(paymentKey, reference);
    const messages = {
      pending: payment.checkout_url ? t("Место зарезервировано до оплаты.") : t("Платёжная ссылка готовится."),
      reconciling: t("Проверяем оплату у провайдера."),
      review: t("Платёж проверяется. Обновите состояние позже."),
      released: t("Срок резерва истёк. Место снова доступно для записи."),
      canceled: t("Оплата отменена."),
      refund_due: payment.refund_status === "succeeded"
        ? t("Место было освобождено. Поздняя оплата возвращена.")
        : t("Место было освобождено. Поздняя оплата отправлена на возврат.")
    };
    const startOver = ["released", "canceled", "refund_due"].includes(payment.status);
    const checkout = payment.checkout_url && node("a", {
      class: "booking-button booking-primary", href: payment.checkout_url,
      target: "_blank", rel: "noopener noreferrer"
    }, [t("Перейти к оплате")]);
    show("payment", t(startOver ? "Предоплата" : "Ожидаем подтверждения оплаты"), [
      selected.length > 0 && summary(false),
      !selected.length && node("strong", {}, [money(payment.amount_minor, payment.currency)]),
      node("p", {}, [preview ? t("Тестовая оплата") : messages[payment.status] || t("Проверьте состояние платежа.")]),
      node("div", {class: "booking-actions"}, [
        checkout,
        action(t("Проверить оплату"), event => pending(event.currentTarget, () => checkPayment(reference))),
        startOver && action(t("Выбрать другое время"), () => {
          storage.remove(paymentKey);
          selected = [];
          command = null;
          if (branch && service) availability(); else next();
        })
      ])
    ]);
    if (!preview && payment.status === "pending" && !checkout && checks < 8) {
      const expected = rendered;
      setTimeout(async () => {
        if (rendered !== expected) return;
        try {
          const response = await fetchPayment(reference);
          if (rendered === expected) showPayment(response, checks + 1);
        } catch { /* The manual status action remains available. */ }
      }, 1200);
    }

  }

  function contactErrors(form, keys) {
    const messages = {name: t("Укажите имя."), phone: t("Проверьте номер телефона."), comment: t("Введите комментарий.")};
    let first = null;
    for (const key of keys) {
      const field = form.elements.namedItem(key);
      if (!field || !messages[key]) continue;
      const errorId = "booking-error-" + key;
      if (!document.getElementById(errorId)) {
        field.after(node("span", {id: errorId, class: "booking-field-error"}, [messages[key]]));
      }
      field.setAttribute("aria-invalid", "true");
      field.setAttribute("aria-describedby", errorId);
      first ||= field;
    }
    first?.focus();
    return !!first;
  }

  async function submitBooking(payload, key) {
    setStatus(t("Подтверждаем запись…"));
    stage.inert = true;
    if (navigation) navigation.inert = true;
    try {
      return await api("/bookings", payload, key);
    } finally {
      stage.inert = false;
      if (navigation) navigation.inert = false;
      setStatus("");
    }
  }

  function attribution() {
    const query = new URLSearchParams(location.search);
    const keys = ["utm_source", "utm_medium", "utm_campaign", "utm_content", "utm_term",
      "campaign_id", "yclid", "ClientID"];
    return Object.fromEntries(keys.filter(key => query.has(key)).map(key => [key, query.get(key)]));
  }

  function confirmButton(form) {
    const label = paymentPolicy() && !passId ? t("Перейти к предоплате") : t("Подтвердить запись");
    const button = node("button", {type: "submit", class: "booking-button booking-primary"}, [label]);
    form.addEventListener("submit", event => {
      event.preventDefault();
      pending(button, async () => {
        const needsEmail = content.fields.some(field => field.key === "email" && field.required);
        if (needsEmail && !emailVerified) {
          setStatus(t("Подтвердите почту для уведомлений."));
          return;
        }
        const payload = {name: details.name, phone: details.phone, consents: agreements, requests: requests()};
        if (passId) payload.pass_id = passId;
        if (agreements.analytics === true) {
          payload.attribution = attribution();
        }
        if (agreements.analytics === true && funnelToken) {
          funnelSteps.add("submitted");
          flushFunnel();
          payload.funnel = funnelToken;
        }
        const fingerprint = JSON.stringify(payload);
        if (command?.fingerprint !== fingerprint) command = {fingerprint, key: crypto.randomUUID()};
        try {
          button.textContent = label;
          const result = await submitBooking(payload, command.key);
          if (preview && Array.isArray(result)) bookingSuccess([], summary(false));
          else if (result.booking_ids && !result.payment_reference) {
            bookingSuccess(result.booking_ids, result.visits.length ? receipt(result.visits) : summary(false));
          } else showPayment(result);
        } catch (error) {
          if (!error.error || error.error === "temporarily_unavailable") {
            button.textContent = t("Повторить проверку записи");
            setStatus(t("Результат записи пока неизвестен. Повторите проверку."));
            return;
          }
          const fieldErrors = error.error === "comment_required" ? ["comment"] : error.fields;
          if (fieldErrors && contactErrors(form, fieldErrors)) return;
          if (error.error === "pass_unavailable" && passId) {
            passId = null;
            passOptions = null;
            contacts();
            setStatus(errorText(error));
            return;
          }
          if (groupMode && conditional && error.error === "offer_changed") {
            selected = [];
            await groupSchedule();
            setStatus(errorText(error));
            return;
          }
          if (quoted && !groupMode && error.error === "offer_changed") {
            const starts = selected[0].starts_at;
            selected = [];
            individualTime = null;
            await classicTime(starts, true);
            setStatus(errorText(error));
            return;
          }
          if (error.error === "unavailable") {
            individualTime = null;
            const rejected = error.selections || [];
            selected = !groupMode ? [] : selected.filter(row =>
              !rejected.some(item => item.session_id === row.session_id));
            await availability();
          }
          throw error;
        }
      });
    });
    return button;
  }

  function passControls() {
    if (!passMode() || passMode() === "standard") return null;
    const authenticated = identity?.authenticated;
    const fingerprint = JSON.stringify([token, selected.map(row => [row.session_id || row.starts_at, row.service_id || service.id, row.performer_id, row.seats || 1])]);
    if (passFingerprint !== fingerprint) {
      passId = null;
      passOptions = null;
      passFingerprint = fingerprint;
    }
    const visits = selected.reduce((sum, row) => sum + (row.seats || 1), 0);
    return node("fieldset", {class: "booking-stack"}, [
      node("legend", {}, [t("Абонемент")]),
      !authenticated && node("p", {}, [t("Войдите, чтобы выбрать абонемент.")]),
      authenticated && passOptions === null && action(t("Показать подходящие абонементы"), event =>
        pending(event.currentTarget, async () => {
          passOptions = await api("/passes/applicable", {requests: requests().map(({comment, ...item}) => item)});
          contacts();
        })),
      passOptions && !passOptions.length && node("p", {}, [t("На выбранные даты и места нет подходящего абонемента. Измените набор или свяжитесь со студией.")]),
      passOptions && !passOptions.length && conditional?.pass_shop_url && node("a", {
        href: conditional.pass_shop_url, target: "_blank", rel: "noopener noreferrer"
      }, [t("Открыть витрину абонементов")]),
      passOptions?.map(pass => action(t("Абонемент №") + pass.id + t(" осталось ") + pass.available +
        t(", будет использовано ") + visits +
        (pass.expires_at ? t(" действует до ") + visitTime(pass.expires_at, branch.time_zone) : ""),
        () => { passId = pass.id; contacts(); },
        {"aria-pressed": passId === pass.id ? "true" : "false"})),
      passId && passMode() === "optional" && action(t("Продолжить без абонемента"), () => { passId = null; contacts(); })
    ]);
  }

  function contacts() {
    if (!selected.length) return availability();
    const canBook = !content.contact_required || identity?.contact_verified || identity?.provider === "vk";
    const fields = new Map(content.fields.map(field => [field.key, field]));
    if (classic && !fields.has("comment")) fields.set("comment", {key: "comment", required: false});
    for (const key of ["name", "phone"]) {
      if (!fields.has(key)) fields.set(key, {key, required: true});
    }
    const form = node("form", {class: "booking-stack booking-contacts"}, [node("h3", {}, [t("Контакты")])]);
    for (const field of fields.values()) {
      const key = field.key;
      if (!labels[key] || (key === "phone" && identity?.contact_verified)) continue;
      if (key === "email") {
        form.append(emailControls());
        continue;
      }
      form.append(input(key, labels[key], {
        required: field.required, type: {phone: "tel", comment: "textarea"}[key] || "text",
        maxlength: {phone: 40, comment: 2000}[key] || 160,
        autocomplete: {name: "name", phone: "tel"}[key]
      }));
    }
    const consents = node("div", {class: "booking-stack booking-consents"});
    for (const consent of content.consents) {
      const label = node("span", {}, [consent.text || consentLabels[consent.purpose] || consent.purpose]);
      if (typeof consent.url === "string" && consent.url.startsWith("https://")) {
        label.append(" ", node("a", {href: consent.url, target: "_blank", rel: "noopener"}, [t("Условия")]));
      }
      consents.append(checkbox(label, agreements[consent.purpose], value => {
        agreements[consent.purpose] = value;
        if (consent.purpose === "analytics" && value) flushFunnel();
      }, consent.required));
    }

    const methodButtons = methods.filter(method => method !== "guest" && (!content.contact_required || method !== "email"));
    if (!canBook || (!identity?.authenticated && methodButtons.length)) {
      const panel = document.getElementById("booking-contact-disclosure").content.cloneNode(true);
      panel.querySelector("details").open = !canBook;
      panel.querySelector("[data-contact-title]").textContent = canBook ? t("Войти перед записью") : t("Подтвердите контакт");
      const actions = methodButtons.length ? methodButtons.map(method =>
        action(providers[method], event => pending(event.currentTarget, () => login(method))))
        : [node("p", {class: "booking-muted"}, [t("Способы подтверждения сейчас недоступны. Свяжитесь со студией.")])];
      panel.querySelector("[data-contact-methods]").append(...actions);
      form.append(panel);
    }
    let primary;
    if (canBook) {
      if (service?.trial_enabled) {
        form.append(checkbox(t("Пробное посещение") + " " + money(service.trial_price_minor, "RUB"), trialPrice() != null, checked => {
          trialServiceId = checked ? service.id : null;
          contacts();
        }));
      }
      const passes = passControls();
      if (passes) form.append(passes);
      const policy = !passId && paymentPolicy();
      const undefinedAmount = policy && selected.some(item => ceiling(item) != null) && trialPrice() == null;
      if (undefinedAmount) form.append(node("p", {role: "status"}, [t("Для предоплаты нужна точная цена. Выберите другого сотрудника или свяжитесь со студией.")]));
      else if (policy) form.append(node("p", {class: "booking-muted"}, [
        policy.available
          ? [t("Предоплата"), " · ", money(selectionTotal(), trialPrice() == null ? selected[0].currency : "RUB"),
              " ", t("Запись подтвердится после полной предоплаты.")]
          : t("Предоплата сейчас недоступна. Свяжитесь со студией.")
      ]));
      if ((passMode() !== "required" || passId) && !undefinedAmount && (!policy || policy.available)) primary = confirmButton(form);
    }
    if (consents.childElementCount) form.append(consents);
    form.append(bookingTotal(primary));
    show("contact", t("Проверьте запись"), classic
      ? node("div", {class: "booking-flow-grid booking-contact-layout"}, [
          node("aside", {class: "booking-contact-summary"}, [summary()]),
          form
        ])
      : [summary(), form], availability);
  }

  async function flow() {
    if (!token) {
      const selection = {};
      if (branch) selection.branch_id = branch.id;
      if (service) selection.service_id = service.id;
      if (performer && performer.id !== "any") selection.performer_id = performer.id;
      const payload = {selection};
      if (agreements.analytics === true) {
        payload.consents = {analytics: true};
        payload.attribution = attribution();
      }
      const result = await api("/login", payload);
      setToken(result.token);
    }
  }

  function emailControls() {
    const box = node("fieldset", {class: "booking-stack"}, [node("legend", {}, [t("Почта для уведомлений")])]);
    if (emailVerified) {
      box.append(node("p", {}, [t("Адрес подтверждён")]), action(t("Изменить адрес"), () => {
        emailVerified = false;
        emailAttempt = null;
        contacts();
      }));
      return box;
    }
    const email = input("email", t("Адрес"), {type: "email", autocomplete: "email"});
    const consent = node("input", {type: "checkbox"});
    box.append(email, node("label", {class: "booking-check"}, [consent, t("Получать письма об этой записи")]),
      action(t("Отправить код"), event => pending(event.currentTarget, async () => {
        if (!details.email || !consent.checked || !email.querySelector("input").reportValidity()) {
          setStatus(t("Укажите почту и подтвердите согласие получать письма о записи."));
          return;
        }
        await flow();
        emailAttempt = await api("/contact/email", {email: details.email, consent: true});
        contacts();
      })));
    if (emailAttempt) {
      const code = input("emailCode", t("Код из письма"), {inputmode: "numeric", autocomplete: "one-time-code"});
      box.append(code, action(t("Подтвердить почту"), event => pending(event.currentTarget, async () => {
        await api("/contact/email/verify", {id: emailAttempt.id, code: details.emailCode});
        emailVerified = true;
        emailAttempt = null;
        details.emailCode = "";
        contacts();
      })));
    }
    return box;
  }

  function canonicalLink() {
    const url = new URL(config.url);
    url.search = new URLSearchParams({lang: locale, branch_id: branch.id, service_id: service.id,
      ...(selected[0]?.session_id ? {session_id: selected[0].session_id} :
        {starts_at: selected[0].starts_at, performer_id: selected[0].performer_id})});
    if (agreements.analytics === true) {
      for (const [key, value] of Object.entries(attribution())) url.searchParams.set(key, value);
      const source = new URLSearchParams(location.search).get("source");
      if (source) url.searchParams.set("source", source);
    }
    return url.href;
  }

  async function login(method, {back = contacts, done = contacts, forHistory = false} = {}) {
    if (preview) {
      show("login", t("Тестовое подтверждение: ") + providers[method], [
        action(t("Подтвердить"), () => {
          identity = {authenticated: true, contact_verified: true};
          done();
        }, {class: "booking-button booking-primary"})
      ], back);
      return;
    }
    if (["vk", "telegram"].includes(method) && (window.top !== window || new URL(config.url).origin !== location.origin)) {
      show("login", t("Продолжите на странице записи"), node("a", {
        href: forHistory ? new URL("?history=1", config.url).href : canonicalLink(), target: "_blank", rel: "noopener"
      }, [t("Открыть форму и войти")]), back);
      return;
    }
    if (["call", "sms"].includes(method) && !details.phone) {
      setStatus(t("Сначала укажите номер телефона."));
      stage.querySelector('input[name="phone"]')?.focus();
      return;
    }
    await flow();
    if (method === "email") return emailLogin(back, done);
    attempt = await api("/login/" + method, {phone: details.phone});
    if (attempt.action === "redirect") {
      if (forHistory) storage.set(historyKey, "1");
      else storage.set(tokenKey + ":selection", JSON.stringify({
        branch: branch.id, service: service.id, performer: performer?.id, selected, groupMode, date,
        details: {name: details.name, phone: details.phone, email: details.email, comment: details.comment},
        agreements, funnelToken, funnelSteps: [...funnelSteps]
      }));
      location.assign(attempt.launch_url);
      return;
    }
    const numberLinks = (attempt.numbers || []).map(number =>
      node("p", {}, [node("a", {href: "tel:" + number}, [number])]));
    const codeLabel = attempt.action === "enter_code" ?
      input("code", t("Код из SMS"), {inputmode: "numeric", autocomplete: "one-time-code"}) : null;
    show("login", t("Подтверждение телефона"), [
      codeLabel, ...numberLinks,
      node("div", {class: "booking-actions"}, [
        action(t("Проверить"), event => pending(event.currentTarget, async () => {
          identity = await api("/login/" + method + "/verify", {state: attempt.state, code: details.code});
          if (identity.token) setToken(identity.token);
          if (identity.contact_verified || identity.authenticated) done();
          else setStatus(t("Ожидаем подтверждения телефона."));
        }))
      ])
    ], back);
  }

  function emailLogin(back, done) {
    const confirmation = input("loginEmail", t("Почта"), {type: "email", autocomplete: "email"});
    const purpose = "login";
    show("login", t("Вход по почте"), [confirmation, node("div", {class: "booking-actions"}, [
      action(t("Отправить код"), event => pending(event.currentTarget, async () => {
        if (!confirmation.querySelector("input").reportValidity() || !details.loginEmail) return;
        const request = await api("/login/email", {purpose, email: details.loginEmail});
        show("login", t("Введите код из письма"), [
          input("loginCode", t("Код"), {inputmode: "numeric", autocomplete: "one-time-code"}),
          action(t("Войти"), event => pending(event.currentTarget, async () => {
            identity = await api("/login/email/verify", {purpose, id: request.id, code: details.loginCode});
            if (identity.token) setToken(identity.token);
            done();
          }))
        ], back);
      }))
    ])], back);
  }

  function restoreLanguage() {
    const saved = languageState;
    languageState = null;
    if (!saved) return false;
    branch = lookup("branch", saved.branch);
    service = lookup("service", saved.service);
    performer = saved.performer === "any" ? anyPerson() : lookup("performer", saved.performer);
    ({classicPath, date, weekStart, datePicked, individualTime, individualEdit,
      groupMode, modeChosen, groupPresetUsed, groupDay, branchView, selected,
      details, agreements, command, emailVerified, passId, passOptions, passFingerprint} = saved);
    dirty = Object.values(details).some(Boolean);
    notifyParent("ritmica:dirty", {value: dirty, language: locale});
    if (saved.funnelToken && agreements.analytics === true) {
      funnelToken = saved.funnelToken;
      for (const step of saved.funnelSteps) funnelSteps.add(step);
    }

    const screens = {
      contact: () => branch && service && selected.length ? contacts() : next(),
      availability, date: selectDate,
      options: () => individualTime ? individualOptions() : classicTime(saved.starts),
      classic: classicHome, "booking-kind": chooseBookingKind,
      branch: () => classic ? classicBranch(null) : individual ? individualBranches() : selectBranch(),
      menu: () => individual ? individualMenu() : menu(),
      service: () => classic ? classicServices(classicHome) : individual ? individualList("service") : selectService(),
      performer: () => classic ? classicPerformers(classicHome, !!service) :
        individual ? individualList("performer") : selectPerformer(),
      history, "history-login": historyLogin
    };
    (screens[saved.step] || next)();
    return true;
  }

  async function start() {
    if (quoted) {
      show("loading", t("Онлайн-запись"), node("p", {role: "status"}, [t("Загружаем услуги…")]));
      try {
        offers = compactOffers(await api("/catalog?format=compact"));
        branch = lookup("branch", preset.branch_id);
        service = lookup("service", preset.service_id);
        performer = lookup("performer", preset.performer_id);
        classicPath = performer && !service ? "performer" : (service ? "service" : null);
        groupMode = groupKind === "group" || (groupKind === "mixed" && modeChosen);
        date = null;
      } catch (error) {
        show("loading", t("Не удалось загрузить услуги"), action(t("Повторить"), start));
        setStatus(errorText(error));
        return;
      }
    }
    const openHistory = historyRequested || storage.get(historyKey) === "1";
    storage.remove(historyKey);
    const payment = openHistory ? null : storage.get(paymentKey);
    if (payment) {
      try {
        await checkPayment(payment);
        return;
      } catch (error) {
        if (error.error === "not_found") storage.remove(paymentKey);
        else {
          show("payment", t("Предоплата"), [
            action(t("Проверить оплату"), event => pending(event.currentTarget, () => checkPayment(payment)))
          ]);
          setStatus(errorText(error));
          return;
        }
      }
    }
    if (token) {
      try { identity = await api("/login"); }
      catch { setToken(null); }
      const stored = openHistory ? null : storage.get(tokenKey + ":selection");
      if (stored) {
        storage.remove(tokenKey + ":selection");
        try {
          const saved = JSON.parse(stored);
          branch = lookup("branch", saved.branch);
          service = lookup("service", saved.service);
          performer = lookup("performer", saved.performer);
          groupMode = saved.groupMode;
          modeChosen = true;
          date = saved.date;
          details = {...details, ...saved.details};
          dirty = Object.values(details).some(Boolean);
          notifyParent("ritmica:dirty", {value: dirty, language: locale});
          agreements = {...agreements, ...saved.agreements};
          if (saved.funnelToken && agreements.analytics === true) {
            funnelToken = saved.funnelToken;
            for (const step of saved.funnelSteps || []) funnelSteps.add(step);
          }
          selected = saved.selected;
          if (branch && service && selected.length) return contacts();
        } catch { /* The current catalogue remains usable. */ }
      }
    }

    if (!openHistory && restoreLanguage()) return;

    if (!branch) {
      const available = entity(matching(), "branch");
      if (available.length === 1) branch = available[0];
    }
    if (openHistory) return history();
    const rawTime = config.invitation?.starts_at || preset.starts_at || config.session?.starts_at;
    if (conditional && (!modeChosen || groupMode)) {
      if (groupMode && config.session?.starts_at && branch) {
        date = new Intl.DateTimeFormat("sv-SE", {timeZone: branch.time_zone}).format(new Date(config.session.starts_at));
      }
      return next();
    }
    if (individual) return branch && rawTime ? goToIndividualTime(rawTime) : individualNext();
    if (classic) {
      if (branch && service && rawTime) {
        const first = today(branch.time_zone);
        const day = new Intl.DateTimeFormat("sv-SE", {timeZone: branch.time_zone}).format(new Date(rawTime));
        const elapsed = Math.round((Date.parse(day) - Date.parse(first)) / 86400000);
        if (elapsed >= 0 && elapsed <= branch.booking_horizon_days) {
          weekStart = addDays(first, Math.floor(elapsed / 7) * 7);
          date = day;
          return classicTime(rawTime);
        }
        setStatus(t("Время по ссылке уже недоступно. Выберите другое."));
      }
      return classicNext();
    }
    if (branch && service && (rawTime || preset.session_id)) {
      if (rawTime) date = new Intl.DateTimeFormat("sv-SE", {timeZone: branch.time_zone}).format(new Date(rawTime));
      try {
        const data = await api("/availability?" + searchParams(date || today(branch.time_zone)));
        const match = (groupMode ? data.sessions : data.slots).find(matchesPreset);
        if (match && (!groupMode || match.remaining > 0)) {
          selected = [match];
          return contacts();
        }
        setStatus(t("Время по ссылке уже недоступно. Выберите другое."));
      } catch (error) {
        setStatus(errorText(error));
      }
    }
    if (root.dataset.mode !== "groups" && Object.keys(preset).length === 0) {
      const firstSteps = {
        branch: selectBranch,
        date: selectDate,
        menu,
        service: selectService,
        performer: () => selectPerformer(selectBranch),
        availability
      };
      const first = firstSteps[root.dataset.firstStep];
      if (first) return first();
    }
    next();
  }

  start();
})();
