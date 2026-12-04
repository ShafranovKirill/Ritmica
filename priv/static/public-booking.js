(() => {
  const root = document.querySelector("#public-booking");
  if (!root) return;

  const config = JSON.parse(root.dataset.config);
  const {catalog, content} = config;
  const methods = config.available_login_methods;
  const offers = catalog.offerings;
  const preset = {...config.session, ...config.preselection};
  const booking = content.blocks.booking || {};
  const scenario = content.paths[0];
  const groups = config.groups && content.paths.includes("group_schedule");
  const tokenKey = "ritmica-booking:" + catalog.slug;
  const paymentKey = tokenKey + ":payment";
  const stage = root.querySelector("[data-booking-stage]");
  const notice = root.querySelector("[data-booking-status]");
  const labels = {name: "Имя", phone: "Телефон", email: "Email для уведомлений", comment: "Комментарий"};
  const consentLabels = {analytics: "Согласие на аналитику", marketing: "Согласие на маркетинг"};
  const providers = {sms: "SMS", call: "Звонок", vk: "VK ID", telegram: "Telegram Login", email: "Email"};
  const unique = (items, key) => [...new Map(items.map(item => [item[key], item])).values()];
  const entity = (items, key) => unique(items.map(item => item[key]), "id");
  const lookup = (key, id) => entity(offers, key).find(item => item.id === id);
  const setStatus = message => { notice.textContent = message; };
  const today = zone => new Intl.DateTimeFormat("sv-SE", {timeZone: zone}).format(new Date());
  const clock = (value, zone) => new Intl.DateTimeFormat("ru", {
    hour: "2-digit", minute: "2-digit", timeZone: zone
  }).format(new Date(value));
  const dateLabel = date => new Intl.DateTimeFormat("ru", {
    day: "numeric", month: "long", timeZone: "UTC"
  }).format(new Date(date + "T12:00:00Z"));
  const addDays = (date, count) => new Date(Date.parse(date + "T12:00:00Z") + count * 86400000)
    .toISOString().slice(0, 10);
  const money = (minor, currency) => new Intl.NumberFormat("ru", {
    style: "currency", currency, maximumFractionDigits: 2
  }).format(minor / 100);
  const price = offer => money(offer.price_minor, offer.currency);

  let branch = lookup("branch", preset.branch_id);
  let service = lookup("service", preset.service_id || (scenario === "preselected" && booking.service_id));
  let performer = lookup("performer", preset.performer_id || (scenario === "preselected" && booking.performer_id));
  let groupMode = groups && (scenario === "group_schedule" || root.dataset.mode === "groups" || !!preset.session_id);
  let date = branch && today(branch.time_zone);
  let datePicked = false;
  let selected = [];
  let choices = [];
  let details = {name: "", phone: "", email: "", comment: ""};
  let agreements = {};
  const storage = {
    get(key) { try { return sessionStorage.getItem(key); } catch { return null; } },
    set(key, value) { try { sessionStorage.setItem(key, value); } catch { /* optional */ } },
    remove(key) { try { sessionStorage.removeItem(key); } catch { /* optional */ } }
  };
  let token = window.top === window ? storage.get(tokenKey) : null;
  let identity = null;
  let emailVerified = false;
  let emailAttempt = null;
  let attempt = null;
  let command = null;
  let rendered = 0;
  let currentStep = null;

  function node(tag, attrs = {}, children = []) {
    const element = document.createElement(tag);
    for (const [key, value] of Object.entries(attrs)) {
      if (value !== null && value !== undefined && value !== false) {
        element.setAttribute(key, value === true ? "" : value);
      }
    }
    for (const child of children.flat()) {
      if (child !== null && child !== undefined && child !== false) element.append(child);
    }
    return element;
  }

  function action(text, run, attrs = {}) {
    const button = node("button", {type: "button", class: "booking-button", ...attrs}, [text]);
    button.addEventListener("click", run);
    return button;
  }

  function choice(text, detail, icon, run, attrs = {}) {
    const button = action("", run, {class: "booking-choice", ...attrs});
    button.append(node("span", {class: "booking-choice-icon", "aria-hidden": "true"}, [icon]),
      node("span", {}, [node("strong", {}, [text]), detail && node("small", {}, [detail])]),
      node("span", {"aria-hidden": "true"}, ["›"]));
    return button;
  }

  function input(key, label, attrs = {}) {
    const {type, ...attributes} = attrs;
    const field = node(type === "textarea" ? "textarea" : "input", {
      name: key, type: type === "textarea" ? null : type, ...attributes
    });
    field.value = details[key] || "";
    field.addEventListener("input", () => {
      details[key] = field.value;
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

  async function api(path, body, key) {
    const headers = {"Accept": "application/json"};
    if (body) headers["Content-Type"] = "application/json";
    if (token) headers.Authorization = "Bearer " + token;
    if (key) headers["Idempotency-Key"] = key;
    const response = await fetch(root.dataset.api + path, {
      method: body ? "POST" : "GET", headers, body: body && JSON.stringify(body)
    });
    const result = await response.json();
    if (!response.ok || result.error) throw result;
    return result.data;
  }

  function setToken(value) {
    token = value;
    if (window.top !== window) return;
    if (value) storage.set(tokenKey, value);
    else storage.remove(tokenKey);
  }

  function errorText(error) {
    return ({
      unavailable: "Выбранное время уже занято. Проверьте актуальное расписание.",
      contact_required: "Подтвердите контакт, чтобы записаться.",
      consent_required: "Проверьте обязательные согласия.",
      email_required: "Подтвердите email для уведомлений.",
      comment_required: "Заполните комментарий к записи.",
      invalid_phone: "Проверьте номер телефона.",
      invalid_input: "Проверьте введённые данные.",
      invalid_code: "Проверьте код.",
      pending: "Подтверждение ещё не получено. Повторите проверку.",
      expired: "Срок подтверждения истёк. Запросите новый код.",
      rate_limited: "Слишком много запросов. Повторите немного позже.",
      prepayment_required: "Для услуги нужна предоплата. Обратитесь в студию.",
      provider_not_configured: "Канал входа сейчас недоступен.",
      provider_unavailable: "Канал входа сейчас недоступен.",
      not_found: "Этот вариант больше недоступен. Обновите страницу."
    })[error.error] || "Не удалось выполнить действие. Повторите попытку.";
  }

  async function pending(button, work) {
    if (button.disabled) return;
    button.disabled = true;
    setStatus("");
    try { await work(); }
    catch (error) { setStatus(errorText(error)); }
    finally { button.disabled = false; }
  }

  function show(step, title, elements, previous) {
    currentStep = step;
    rendered++;
    const heading = node("h2", {tabindex: "-1"}, [title]);
    stage.replaceChildren(node("section", {class: "booking-stage"}, [
      previous && action("← Назад", previous, {class: "booking-back"}), heading, elements
    ]));
    if (rendered > 1) heading.focus({preventScroll: true});
  }

  function matching({ignoreService = false, ignorePerformer = false} = {}) {
    return offers.filter(offer => (!branch || offer.branch.id === branch.id)
      && (ignoreService || !service || offer.service.id === service.id)
      && (ignorePerformer || !performer || performer.id === "any" || offer.performer.id === performer.id));
  }

  function selectBranch() {
    const rows = entity(offers, "branch");
    show("branch", "Выберите филиал", rows.length ? rows.map(row =>
      choice(row.name, row.address, "⌖", () => {
        branch = row;
        date = today(row.time_zone);
        selected = [];
        if (!matching().length) { service = null; performer = null; }
        next();
      })) : node("p", {class: "booking-muted"}, ["Сейчас нет доступных услуг."]));
  }

  function modeSwitch() {
    if (!groups || scenario === "group_schedule" || root.dataset.mode === "groups") return null;
    return node("div", {class: "booking-actions", "aria-label": "Вид записи"},
      [[false, "Услуги"], [true, "Групповые занятия"]].map(([value, label]) =>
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
      const prefix = related.every(offer => offer.price_minor === from.price_minor) ? "" : "от ";
      return choice(row.name, groupMode ? prefix + price(from) : row.duration_minutes + " мин · " + prefix + price(from), "≡", () => {
        service = row;
        selected = [];
        next("service");
      });
    });
    show("service", groupMode ? "Выберите занятие" : "Выберите услугу",
      [modeSwitch(), ...cards], back);
  }

  function selectPerformer(back = selectService) {
    const rows = entity(matching({ignorePerformer: true}), "performer");
    const buttons = rows.map(row => choice(row.name, null, "●", () => {
      performer = row;
      selected = [];
      next("performer");
    }));
    if (!booking.specific) buttons.unshift(choice("Любой специалист", null, "○", () => {
      performer = {id: "any", name: "Любой специалист"};
      selected = [];
      next("performer");
    }));
    show("performer", "Выберите специалиста", buttons, back);
  }

  function menu() {
    show("menu", branch.name, [
      modeSwitch(),
      choice("Услуга", service?.name, "≡", () => selectService(menu)),
      choice("Специалист", performer?.name, "●", () => selectPerformer(menu)),
      choice("Дата и время", date && dateLabel(date), "▦", () => {
        if (service) availability();
        else selectService(menu);
      })
    ], selectBranch);
  }

  function next(changed) {
    if (!branch) return selectBranch();
    if (groupMode) return service ? availability() : selectService();
    if (scenario === "time_first" && !datePicked) return selectDate();
    if (scenario === "free_order" && !(service && performer) && changed !== "time") return menu();
    if (scenario === "performer_first" && !performer) return selectPerformer(selectBranch);
    if (!service) return selectService(scenario === "performer_first" ? () => selectPerformer(selectBranch) : selectBranch);
    if (!performer) return selectPerformer();
    return availability();
  }

  function searchParams(day) {
    return new URLSearchParams({
      date: day, branch_id: branch.id, service_id: service.id, performer_id: performer?.id || "any"
    });
  }

  function selectDate() {
    const field = node("input", {type: "date", value: date || today(branch.time_zone), min: today(branch.time_zone)});
    show("date", "Выберите дату", [
      node("label", {class: "booking-field"}, ["Дата", field]),
      node("div", {class: "booking-actions"}, [action("Продолжить", () => {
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
    const field = node("input", {type: "date", "aria-label": "Дата", value: date, min: now});
    field.addEventListener("change", () => { if (field.value >= now) setDate(field.value); });
    return node("div", {class: "booking-date"}, [
      node("div", {class: "booking-actions"}, [
        action("←", () => setDate(addDays(date, -7) < now ? now : addDays(date, -7)), {
          disabled: monday <= now, "aria-label": "Предыдущая неделя"
        }),
        action("→", () => setDate(addDays(date, 7)), {"aria-label": "Следующая неделя"}),
        node("label", {class: "booking-field"}, [field])
      ]),
      node("div", {class: "booking-days", "aria-label": "Дни недели"}, days)
    ]);
  }

  const matchesPreset = row => groupMode ? row.session_id === preset.session_id :
    Date.parse(row.starts_at) === Date.parse(config.invitation?.starts_at || preset.starts_at);
  const performerName = row => lookup("performer", row.performer_id)?.name || "Специалист";
  const localTime = row => clock(row.starts_at, branch.time_zone);

  function chooser(row) {
    const isSelected = selected.some(item => item.session_id === row.session_id);
    return choice(localTime(row) + " · " + performerName(row), row.remaining > 0 ?
      "Мест: " + row.remaining + " · " + price(row) : "Мест нет", "▦", () => {
      selected = isSelected ? selected.filter(item => item.session_id !== row.session_id) : [...selected, row];
      renderAvailability();
    }, {disabled: row.remaining < 1, "aria-pressed": isSelected ? "true" : "false"});
  }

  function renderAvailability() {
    const items = [];
    if (choices.length === 0) items.push(node("p", {class: "booking-muted"}, ["На эту дату свободного времени нет."]));

    if (groupMode) {
      items.push(...choices.map(chooser));
      if (selected.length) items.push(action("Продолжить · " + selected.length, contacts, {class: "booking-button booking-primary"}));
    } else {
      const byTime = (!performer || performer.id === "any") ? unique(choices, "starts_at") : choices;
      const periods = [["Утро", 0, 12], ["День", 12, 18], ["Вечер", 18, 24]];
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
    show("availability", groupMode ? "Расписание занятий" : "Выберите время",
      [datePicker(), ...items], groupMode ? selectService : (scenario === "free_order" ? menu : selectPerformer));
  }

  async function availability() {
    if (!date) date = today(branch.time_zone);
    show("availability", groupMode ? "Расписание занятий" : "Выберите время", [datePicker(),
      node("p", {role: "status"}, ["Загружаем расписание…"])], selectService);
    const request = rendered;
    try {
      const data = await api("/availability?" + searchParams(date));
      if (request !== rendered) return;
      choices = (groupMode ? data.sessions : data.slots).sort((a, b) => a.starts_at.localeCompare(b.starts_at));
      renderAvailability();
    } catch (error) {
      if (request !== rendered) return;
      setStatus(errorText(error));
      show("availability", "Расписание", [datePicker(), action("Повторить", availability)], selectService);
    }
  }

  function summary(editable = true) {
    return node("div", {class: "booking-summary"}, [
      node("strong", {}, [service.name]),
      node("p", {}, [branch.address || branch.name]),
      selected.map(row => node("p", {}, [
        dateLabel(new Intl.DateTimeFormat("sv-SE", {timeZone: branch.time_zone}).format(new Date(row.starts_at))),
        " · ", localTime(row), " · ", performerName(row), " · ", price(row),
        groupMode && editable && action("Убрать", () => {
          selected = selected.filter(item => item.session_id !== row.session_id);
          if (selected.length) contacts(); else availability();
        })
      ]))
    ]);
  }

  function requests() {
    return selected.map(row => groupMode ?
      {branch_id: branch.id, session_id: row.session_id, comment: details.comment} :
      {branch_id: branch.id, service_id: service.id, performer_id: row.performer_id,
        starts_at: row.starts_at, comment: details.comment});
  }

  function bookingSuccess(ids, details = null) {
    show("success", "Запись подтверждена", [details, node("p", {}, [
      ids.length === 1 ? "Номер записи: " + ids[0] : "Номера записей: " + ids.join(", ")
    ])]);
  }

  async function checkPayment(reference) {
    const response = await fetch("/payments/status/" + encodeURIComponent(reference), {
      headers: {"Accept": "application/json"}, cache: "no-store"
    });
    const result = await response.json();
    if (!response.ok || result.error) throw result;
    showPayment(result.data);
  }

  function showPayment(payment) {
    const reference = payment.payment_reference;
    if (payment.status === "succeeded" && payment.booking_ids?.length) {
      storage.remove(paymentKey);
      bookingSuccess(payment.booking_ids, selected.length ? summary(false) : null);
      return;
    }
    storage.set(paymentKey, reference);
    const messages = {
      pending: payment.checkout_url ? "Место зарезервировано до оплаты." : "Платёжная ссылка готовится.",
      reconciling: "Проверяем оплату у провайдера.",
      review: "Платёж проверяется. Обновите состояние позже.",
      released: "Срок резерва истёк. Место снова доступно для записи.",
      canceled: "Оплата отменена.",
      refund_due: payment.refund_status === "succeeded"
        ? "Место было освобождено. Поздняя оплата возвращена."
        : "Место было освобождено. Поздняя оплата отправлена на возврат."
    };
    const startOver = ["released", "canceled", "refund_due"].includes(payment.status);
    const checkout = payment.checkout_url && node("a", {
      class: "booking-button booking-primary", href: payment.checkout_url,
      target: "_blank", rel: "noopener noreferrer"
    }, ["Перейти к оплате"]);
    show("payment", "Предоплата", [
      node("strong", {}, [money(payment.amount_minor, payment.currency)]),
      node("p", {}, [messages[payment.status] || "Проверьте состояние платежа."]),
      node("div", {class: "booking-actions"}, [
        checkout,
        action("Проверить оплату", event => pending(event.currentTarget, () => checkPayment(reference))),
        startOver && action("Выбрать другое время", () => {
          storage.remove(paymentKey);
          selected = [];
          command = null;
          if (branch && service) availability(); else next();
        })
      ])
    ]);
  }

  function confirmButton(form) {
    const button = node("button", {type: "submit", class: "booking-button booking-primary"}, ["Подтвердить запись"]);
    form.addEventListener("submit", event => {
      event.preventDefault();
      pending(button, async () => {
        const needsEmail = content.fields.some(field => field.key === "email" && field.required);
        if (needsEmail && !emailVerified) {
          setStatus("Подтвердите email для уведомлений.");
          return;
        }
        const payload = {name: details.name, phone: details.phone, consents: agreements, requests: requests()};
        if (agreements.analytics === true) {
          const query = new URLSearchParams(window.location.search);
          const trackingKeys = ["utm_source", "utm_medium", "utm_campaign", "utm_content", "utm_term",
            "campaign_id", "yclid", "ClientID"];
          const attribution = Object.fromEntries(trackingKeys.filter(key => query.has(key))
            .map(key => [key, query.get(key)]));
          if (Object.keys(attribution).length) payload.attribution = attribution;
        }
        const fingerprint = JSON.stringify(payload);
        if (command?.fingerprint !== fingerprint) command = {fingerprint, key: crypto.randomUUID()};
        try {
          const result = await api("/bookings", payload, command.key);
          if (Array.isArray(result)) bookingSuccess(result, summary(false));
          else showPayment(result);
        } catch (error) {
          if (error.error === "unavailable") {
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

  function contacts() {
    if (!selected.length) return availability();
    const canBook = !content.contact_required || identity?.contact_verified || identity?.provider === "vk";
    const fields = new Map(content.fields.map(field => [field.key, field]));
    for (const key of ["name", "phone"]) {
      if (!fields.has(key)) fields.set(key, {key, required: true});
    }
    const form = node("form", {class: "booking-stack"});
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
    for (const consent of content.consents) {
      const label = node("span", {}, [consent.text || consentLabels[consent.purpose] || consent.purpose]);
      if (typeof consent.url === "string" && consent.url.startsWith("https://")) {
        label.append(" ", node("a", {href: consent.url, target: "_blank", rel: "noopener"}, ["Условия"]));
      }
      form.append(checkbox(label, agreements[consent.purpose], value => {
        agreements[consent.purpose] = value;
      }, consent.required));
    }

    const methodButtons = methods.filter(method => method !== "guest" && (!content.contact_required || method !== "email"));
    if (!canBook || (!identity?.authenticated && methodButtons.length)) {
      form.append(node("details", {open: !canBook}, [
        node("summary", {}, [canBook ? "Войти перед записью" : "Подтвердите контакт"]),
        node("div", {class: "booking-actions"}, methodButtons.length ? methodButtons.map(method =>
          action(providers[method], event => pending(event.currentTarget, () => login(method))))
          : [node("p", {class: "booking-muted"}, ["Способы подтверждения сейчас недоступны. Свяжитесь со студией."])])
      ]));
    }
    if (canBook) {
      const requiresPrepayment = config.prepayment?.some(policy =>
        policy.service_id === service.id && policy.available
      );
      if (requiresPrepayment) form.append(node("p", {class: "booking-muted"}, [
        "Запись подтвердится после полной предоплаты."
      ]));
      form.append(confirmButton(form));
    }
    show("contact", "Проверьте запись", [summary(), form], availability);
  }

  async function flow() {
    if (!token) {
      const selection = {branch_id: branch.id, service_id: service.id};
      if (performer && performer.id !== "any") selection.performer_id = performer.id;
      const result = await api("/login", {selection});
      setToken(result.token);
    }
  }

  function emailControls() {
    const box = node("fieldset", {class: "booking-stack"}, [node("legend", {}, ["Email для уведомлений"])]);
    if (emailVerified) {
      box.append(node("p", {}, ["Адрес подтверждён"]), action("Изменить адрес", () => {
        emailVerified = false;
        emailAttempt = null;
        contacts();
      }));
      return box;
    }
    const email = input("email", "Адрес", {type: "email", autocomplete: "email"});
    const consent = node("input", {type: "checkbox"});
    box.append(email, node("label", {class: "booking-check"}, [consent, "Получать письма об этой записи"]),
      action("Отправить код", event => pending(event.currentTarget, async () => {
        if (!details.email || !consent.checked || !email.querySelector("input").reportValidity()) {
          setStatus("Укажите email и подтвердите согласие на служебные письма.");
          return;
        }
        await flow();
        emailAttempt = await api("/contact/email", {email: details.email, consent: true});
        contacts();
      })));
    if (emailAttempt) {
      const code = input("emailCode", "Код из письма", {inputmode: "numeric", autocomplete: "one-time-code"});
      box.append(code, action("Подтвердить email", event => pending(event.currentTarget, async () => {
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
    url.search = new URLSearchParams({branch_id: branch.id, service_id: service.id,
      ...(selected[0]?.session_id ? {session_id: selected[0].session_id} :
        {starts_at: selected[0].starts_at, performer_id: selected[0].performer_id})});
    return url.href;
  }

  async function login(method) {
    if (["vk", "telegram"].includes(method) && (window.top !== window || new URL(config.url).origin !== location.origin)) {
      show("login", "Продолжите на странице записи", node("a", {
        href: canonicalLink(), target: "_blank", rel: "noopener"
      }, ["Открыть форму и войти"]), contacts);
      return;
    }
    if (["call", "sms"].includes(method) && !details.phone) {
      setStatus("Сначала укажите номер телефона.");
      stage.querySelector('input[name="phone"]')?.focus();
      return;
    }
    await flow();
    if (method === "email") return emailLogin();
    attempt = await api("/login/" + method, {phone: details.phone});
    if (attempt.action === "redirect") {
      storage.set(tokenKey + ":selection", JSON.stringify({
        branch: branch.id, service: service.id, performer: performer?.id, selected, groupMode, date
      }));
      location.assign(attempt.launch_url);
      return;
    }
    const numberLinks = (attempt.numbers || []).map(number =>
      node("p", {}, [node("a", {href: "tel:" + number}, [number])]));
    const codeLabel = attempt.action === "enter_code" ?
      input("code", "Код из SMS", {inputmode: "numeric", autocomplete: "one-time-code"}) : null;
    show("login", "Подтверждение телефона", [
      codeLabel, ...numberLinks,
      node("div", {class: "booking-actions"}, [
        action("Проверить", event => pending(event.currentTarget, async () => {
          identity = await api("/login/" + method + "/verify", {state: attempt.state, code: details.code});
          if (identity.token) setToken(identity.token);
          if (identity.contact_verified || identity.authenticated) contacts();
          else setStatus("Ожидаем подтверждения телефона.");
        }))
      ])
    ], contacts);
  }

  function emailLogin() {
    const confirmation = input("loginEmail", "Email", {type: "email", autocomplete: "email"});
    const purpose = "login";
    show("login", "Вход по email", [confirmation, node("div", {class: "booking-actions"}, [
      action("Отправить код", event => pending(event.currentTarget, async () => {
        if (!confirmation.querySelector("input").reportValidity() || !details.loginEmail) return;
        const request = await api("/login/email", {purpose, email: details.loginEmail});
        show("login", "Введите код из письма", [
          input("loginCode", "Код", {inputmode: "numeric", autocomplete: "one-time-code"}),
          action("Войти", event => pending(event.currentTarget, async () => {
            identity = await api("/login/email/verify", {purpose, id: request.id, code: details.loginCode});
            if (identity.token) setToken(identity.token);
            contacts();
          }))
        ], contacts);
      }))
    ])], contacts);
  }

  async function start() {
    const payment = storage.get(paymentKey);
    if (payment) {
      try {
        await checkPayment(payment);
        return;
      } catch (error) {
        if (error.error === "not_found") storage.remove(paymentKey);
        else {
          show("payment", "Предоплата", [
            action("Проверить оплату", event => pending(event.currentTarget, () => checkPayment(payment)))
          ]);
          setStatus(errorText(error));
          return;
        }
      }
    }
    if (token) {
      try { identity = await api("/login"); }
      catch { setToken(null); }
      const stored = storage.get(tokenKey + ":selection");
      if (stored) {
        storage.remove(tokenKey + ":selection");
        try {
          const saved = JSON.parse(stored);
          branch = lookup("branch", saved.branch);
          service = lookup("service", saved.service);
          performer = lookup("performer", saved.performer);
          groupMode = saved.groupMode;
          date = saved.date;
          selected = saved.selected;
          if (branch && service && selected.length) return contacts();
        } catch { /* The current catalogue remains usable. */ }
      }
    }

    if (!branch) {
      const available = entity(matching(), "branch");
      if (available.length === 1) branch = available[0];
    }
    const rawTime = config.invitation?.starts_at || preset.starts_at || config.session?.starts_at;
    if (branch && service && (rawTime || preset.session_id)) {
      if (rawTime) date = new Intl.DateTimeFormat("sv-SE", {timeZone: branch.time_zone}).format(new Date(rawTime));
      try {
        const data = await api("/availability?" + searchParams(date || today(branch.time_zone)));
        const match = (groupMode ? data.sessions : data.slots).find(matchesPreset);
        if (match && (!groupMode || match.remaining > 0)) {
          selected = [match];
          return contacts();
        }
        setStatus("Время по ссылке уже недоступно. Выберите другое.");
      } catch (error) {
        setStatus(errorText(error));
      }
    }
    next();
  }

  start();
})();
