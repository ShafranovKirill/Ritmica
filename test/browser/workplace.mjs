import { checkMenu } from "./action_menu.mjs";
import assert from "node:assert/strict";
import { chromium } from "playwright-core";

const browser = await chromium.launch({ channel: "chrome" });
try {
  const page = await browser.newPage({ baseURL: "http://localhost:4000" });
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  page.setDefaultTimeout(8000);
  await page.goto("/panel/sign-in");
  await page.locator("input[name=email]").fill(process.env.TEST_EMAIL);
  await page.locator("#work-password").fill(process.env.TEST_PASSWORD);
  await page.locator("#work-password").press("Enter");
  await page.locator("button[value=skip]").click();
  await page.waitForURL("**/panel/companies/**");

  // Loading must preserve the layout and never expose the fallback before the calendar is ready.
  const loadingProbe = await browser.newPage({ baseURL: "http://localhost:4000" });
  await loadingProbe.context().addCookies(await page.context().cookies());
  async function checkJournalBackdrop(dialog) {
    const color = await dialog.evaluate(el => getComputedStyle(el, "::backdrop").backgroundColor);
    const dark = await page.locator("html").evaluate(el => el.dataset.theme === "dark");
    assert.equal(color, dark ? "rgba(0, 0, 0, 0.64)" : "rgba(0, 0, 0, 0.48)");
  }
  const journalPath = process.env.LOCATION + process.env.GROUP_PATH.split("&record=")[0];
  const fallback = loadingProbe.locator(".work-journal-results[data-has-rows]");
  const calendar = loadingProbe.locator("#journal-calendar");
  const skeleton = calendar.locator(".work-skeleton-shapes");
  let releaseModule;
  const moduleHeld = new Promise(resolve => { releaseModule = resolve; });
  const workplaceModule = "**/work-assets/workplace.js";
  await loadingProbe.route(workplaceModule, async route => {
    await moduleHeld;
    await route.continue();
  });
  await loadingProbe.goto("http://localhost:4000" + journalPath, {waitUntil: "commit"});
  await skeleton.waitFor();
  assert.equal(await fallback.count(), 1);
  assert.equal(await fallback.isVisible(), false);
  assert.equal(await calendar.getAttribute("aria-busy"), "true");
  const pendingBounds = await calendar.boundingBox();
  releaseModule();
  await loadingProbe.locator("#journal-calendar.work-client-ready").waitFor();
  assert.equal(await skeleton.count(), 0);
  assert.equal(await fallback.isVisible(), false);
  const readyBounds = await calendar.boundingBox();
  assert(Math.abs(pendingBounds.height - readyBounds.height) < 4);
  await loadingProbe.unroute(workplaceModule);

  // A superseded LiveView navigation may never emit its stop event.
  const progress = loadingProbe.locator("#work-navigation-loading");
  await loadingProbe.evaluate(() => {
    const start = detail => dispatchEvent(new CustomEvent("phx:page-loading-start", {detail}));
    start({kind: "redirect"});
    window.loadingProbeNavigation = {kind: "redirect"};
    start(window.loadingProbeNavigation);
  });
  await progress.waitFor();
  await loadingProbe.evaluate(() => {
    dispatchEvent(new CustomEvent("phx:page-loading-stop", {detail: window.loadingProbeNavigation}));
  });
  await progress.waitFor({state: "hidden"});

  const calendarScript = "**/work-assets/vendor/event-calendar/event-calendar.min.js";
  await loadingProbe.route(calendarScript, route => route.abort());
  await loadingProbe.reload();
  await fallback.waitFor();
  assert.equal(await calendar.isVisible(), false);
  assert.equal(await loadingProbe.locator(".work-client-fallback-message").isVisible(), true);
  await loadingProbe.unroute(calendarScript);

  // If the entire LiveView module fails, the independent watchdog still restores the server list.
  await loadingProbe.route(workplaceModule, route => route.abort());
  await loadingProbe.reload();
  await fallback.waitFor({timeout: 12000});
  assert.equal(await calendar.isVisible(), false);
  await loadingProbe.close();

  const noScript = await browser.newContext({javaScriptEnabled: false});
  await noScript.addCookies(await page.context().cookies());
  const noScriptPage = await noScript.newPage();
  await noScriptPage.goto("http://localhost:4000" + journalPath);
  assert.equal(await noScriptPage.locator(".work-journal-results[data-has-rows]").isVisible(), true);
  assert.equal(await noScriptPage.locator("#journal-calendar").isVisible(), false);
  await noScript.close();

  const admin = await browser.newPage({ baseURL: "http://localhost:4000" });
  await admin.context().addCookies([{
    url: "http://localhost:4000", name: "_ritmica_work", value: process.env.OPERATOR_COOKIE
  }]);
  for (const width of [1440, 390]) {
    for (const [tab, url, title] of [
      [admin, "/admin", "Компании"],
      [page, process.env.LOCATION + "/work-schedule", "График работы"],
      [page, process.env.LOCATION + "/journal?day=2026-12-18&grouping=spaces", "Расписание"],
    ]) {
      await tab.setViewportSize({ width, height: 800 });
      await tab.goto(url);
      await tab.locator(".phx-connected").first().waitFor();
      await tab.locator("h1").filter({ hasText: title }).first().waitFor({ state: "attached" });
      if (title !== "Расписание") {
        const input = tab.getByRole("searchbox").first();
        await input.waitFor();
        const field = input.locator("..");
        await field.locator(".ritmica-search-icon").waitFor();
        assert(await input.evaluate(el => parseFloat(getComputedStyle(el).paddingInlineEnd) >= 32));
      }
      await tab.keyboard.press("Tab");
      await tab.locator(":focus-visible").first().waitFor();
      assert.equal(new URL(tab.url()).pathname, url.split("?")[0]);
    }
  }
  await admin.close();
  for (const width of [1440, 390]) {
    await page.setViewportSize({ width, height: 800 });
    await page.goto(process.env.LOYALTY);
    await page.locator(".phx-connected").first().waitFor();
    const open = page.locator("#growth-open");
    await open.focus();
    await page.keyboard.press("Enter");
    const form = page.locator("#growth-discount");
    await form.locator("#discount-next").focus();
    await page.keyboard.press("Enter");
    await form.getByText("Страница 2").waitFor();
    await form.locator("#discount-back").click();
    await form.getByText("Страница 1").waitFor();
    await form.locator("input[name=customer_search]").fill("Client");
    await form.locator("#discount-next").waitFor({ state: "detached" });
    assert(await form.evaluate(el => el.scrollWidth <= el.clientWidth + 1));
    await form.locator("button[type=submit]").last().click();
    assert(await form.locator("input[name=name]").evaluate(el => !el.validity.valid && !!el.validationMessage));
    await form.locator("input[name=name]").focus();
    await page.keyboard.press("Escape");
    await page.locator("#growth-open:focus-visible").waitFor();
  }
  for (const width of [1440, 390]) {
    await page.emulateMedia({ reducedMotion: width === 390 ? "reduce" : "no-preference" });
    await page.mouse.move(0, 0);
    await page.setViewportSize({ width, height: 800 });
    await page.goto(process.env.LOCATION + process.env.GROUP_PATH + "&scale=5");
    await page.locator(".phx-connected").first().waitFor();
    const row = page.locator(".schedule-people-list li").first();
    await row.locator("[data-status=arrived]").waitFor();
    const name = row.locator(".schedule-person-name a");
    const linkStyle = el => {
      const { color, fontWeight, textShadow, textDecorationLine } = getComputedStyle(el);
      return { color, fontWeight, textShadow, textDecorationLine, width: el.offsetWidth, height: el.offsetHeight };
    };
    const before = await name.evaluate(linkStyle);
    assert.equal(await name.evaluate(el => getComputedStyle(el, "::after").opacity), "0");
    assert.equal(await name.evaluate(el => getComputedStyle(el, "::after").transitionDuration),
      width === 390 ? "0s" : "0.12s");
    await name.hover();
    await page.waitForFunction(el => getComputedStyle(el, "::after").opacity === "1", await name.elementHandle());
    assert.match(await name.evaluate(el => getComputedStyle(el, "::after").content), /↗/);
    assert.deepEqual(await name.evaluate(linkStyle), before);
    assert.equal(before.textShadow, "none");
    assert.equal(before.textDecorationLine, "none");
    const menu = row.locator(".schedule-person-more");
    await checkMenu(menu, /^participant-actions-/);
    for (const [label, status] of [["Отметить неявку", "absent"], ["Отменить неявку", "arrived"]]) {
      await menu.focus();
      await page.keyboard.press("Enter");
      const action = row.getByRole("button", { name: label, exact: true });
      await action.waitFor();
      await action.focus();
      await page.keyboard.press("Enter");
      await row.locator(`[data-status=${status}]`).waitFor();
      await row.locator(".schedule-person-more:focus-visible").waitFor();
    }
    const journal = await page.locator("#work-journal").elementHandle();
    const card = page.locator("#customer-card:modal");
    const grid = await page.locator("#journal-calendar .ec-time-grid .ec-main").first().elementHandle();
    const scrollTop = await grid.evaluate(el => {
      el.scrollTop = 90;
      return el.scrollTop;
    });
    const historyLength = await page.evaluate(() => history.length);
    await name.click();
    await card.waitFor();
    assert.equal(await journal.evaluate(el => el.isConnected), true);
    assert.equal(new URL(page.url()).pathname, process.env.LOCATION + "/journal");
    await card.locator("#customer-card-panel-tab-contacts").click();
    await card.locator("#customer-consent").waitFor();
    await card.locator("#customer-card-panel-tab-visits").click();
    await card.locator("[title='К записи']").click();
    const visit = page.locator("#visit-sheet:modal");
    await visit.waitFor();
    await checkJournalBackdrop(visit);
    assert.equal(await journal.evaluate(el => el.isConnected), true);
    for (const [dialog, label] of [[visit, "Назад к клиенту"], [card, "Назад к занятию"]]) {
      const arrow = dialog.getByRole("link", { name: label, exact: true });
      await arrow.waitFor();
      assert.equal(await arrow.getAttribute("data-tooltip"), label);
      assert.equal(await arrow.innerText(), "");
      assert.ok(await arrow.evaluate(el => {
        const caption = el.parentElement.getBoundingClientRect();
        const title = el.parentElement.nextElementSibling.getBoundingClientRect();
        const box = el.getBoundingClientRect();
        return Math.abs(box.y + box.height / 2 - caption.y - caption.height / 2) < 1 &&
          title.y >= caption.bottom && box.width >= 40 && box.height >= 40;
      }));
      await arrow.hover();
      await dialog.locator("#work-tooltip").filter({ hasText: label }).waitFor();
      await arrow.focus();
      await page.keyboard.press("Enter");
    }
    await name.waitFor();
    assert.equal(await page.evaluate(() => history.length), historyLength);
    await name.press("Enter");
    await card.waitFor();
    await page.keyboard.press("Escape");
    await card.waitFor({state: "detached"});
    assert.equal(await journal.evaluate(el => el.isConnected), true);
    assert.equal(await page.locator("dialog:modal").count(), 0);
    assert.equal(await grid.evaluate(el => el.isConnected && el.scrollTop), scrollTop);
    assert.equal(new URL(page.url()).searchParams.get("scale"), "5");
    await page.goto(journalPath);
    await page.locator(".phx-connected").first().waitFor();
    await page.locator("#journal-new-booking").click();
    const booking = page.locator("#new-booking-sheet:modal");
    await booking.waitFor();
    await checkJournalBackdrop(booking);
    await page.keyboard.press("Escape");
    await booking.waitFor({state:"detached"});
  }
  await page.emulateMedia({ reducedMotion: "no-preference" });
  await page.goto(process.env.SEGMENTS);
  await page.locator(".phx-connected").first().waitFor();
  for (const width of [1440, 840, 390]) {
    await page.setViewportSize({ width, height: 800 });
    const opener = page.locator("#crm-edit-inactive");
    await opener.focus();
    await opener.press("Enter");
    const editor = page.locator("#segment-editor:modal");
    await editor.locator("#growth-segment").waitFor();
    await editor.locator("#segment_name:focus").waitFor();
    assert.equal(await editor.locator('input[name="inactive_days"]').inputValue(), "30");
    await page.keyboard.press("Shift+Tab");
    assert.equal(await page.evaluate(() => document.activeElement.closest("dialog")?.id), "segment-editor");
    await page.keyboard.press("Tab");
    assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).overflowY), "hidden");
    if (width === 390) {
      await editor.locator("#segment-name-navigation").getByRole("button", { name: "Итог", exact: true }).press("Enter");
      await editor.locator("#segment-result:focus").waitFor();
      await editor.locator("#preview-segment").press("Enter");
      const result = editor.locator("#segment-preview-result");
      await result.getByText("Подходят по условиям").waitFor();
      await editor.locator('input[name="name"]').fill("Несуществующее имя");
      await result.getByText("Условия изменились. Проверьте состав ещё раз.").waitFor();
      await editor.locator("#preview-segment").press("Enter");
      await result.getByText("Подходящих клиентов нет.").waitFor();
      await page.keyboard.press("Escape");
      const leave = page.locator("#segment-editor-leave:modal");
      await leave.getByRole("button", { name: "Продолжить редактирование" }).press("Enter");
      await leave.waitFor({ state: "hidden" });
      await editor.waitFor();
      const segmentName = editor.locator("#segment_name");
      await segmentName.fill("");
      await page.keyboard.press("Escape");
      await leave.getByRole("button", { name: "Сохранить и выйти" }).press("Enter");
      await leave.waitFor({ state: "hidden" });
      await editor.locator("#segment_name:focus:invalid").waitFor();

      await segmentName.fill("   ");
      await page.keyboard.press("Escape");
      await leave.getByRole("button", { name: "Сохранить и выйти" }).press("Enter");
      await editor.locator('#segment_name:focus[aria-invalid="true"]').waitFor();
      await leave.waitFor({ state: "hidden" });

      await page.keyboard.press("Escape");
      await leave.getByRole("button", { name: "Выйти без сохранения" }).press("Enter");
    } else {
      await page.keyboard.press("Escape");
    }
    await editor.waitFor({ state: "hidden" });
    await page.locator("#crm-edit-inactive:focus").waitFor();
    assert.notEqual(await page.evaluate(() => getComputedStyle(document.documentElement).overflowY), "hidden");
  }

  await page.locator("#crm-open-never").click();
  await page.locator("#crm-card [phx-click=enable]").click();
  const customer = page.locator("#crm-card").getByRole("link", { name: process.env.CUSTOMER, exact: true });
  await customer.click();
  await page.locator("#customer-card:modal").waitFor();
  assert.equal(await page.locator("#customer-search").count(), 0);
  assert.ok(await page.locator("#crm-directory").isVisible());
  assert.equal(await page.locator("dialog:modal").count(), 1);
  assert.equal(await page.locator("#crm-card").count(), 0);
  await page.keyboard.press("Escape");
  await page.locator("#customer-card").waitFor({ state: "detached" });
  await customer.waitFor();
  await page.locator("#segment-campaign").press("Enter");
  const composer = page.locator("#growth-sheet:modal");
  await composer.locator("#campaign-title:focus").waitFor();
  await page.keyboard.press("Tab");
  await page.keyboard.press("Shift+Tab");
  assert.equal(await page.evaluate(() => document.activeElement.closest("dialog")?.id), "growth-sheet");
  const channel = composer.getByRole("combobox").last();
  await channel.press("Enter");
  await channel.press("ArrowDown");
  await channel.press("Escape");
  await channel.waitFor();
  await composer.locator("textarea").fill("Synthetic draft");
  await composer.getByRole("button", {name: "Проверить аудиторию"}).press("Enter");
  await composer.locator("#growth-preview").waitFor();
  await composer.locator("#campaign-audience").getByText("Нет согласия на маркетинг").first().waitFor();
  for (const width of [1440,390,320]) {
    await page.setViewportSize({width,height:800});
    assert.ok(await composer.evaluate(el => el.scrollWidth <= el.clientWidth + 1), "composer " + width);
  }
  await composer.getByRole("button", {name: "Далее",exact:true}).press("Enter");
  await composer.getByText("11–20 / 31").waitFor();
  await composer.getByRole("button", {name: "Изменить",exact:true}).press("Enter");
  const scenario = composer.getByRole("combobox").first();
  await scenario.press("Enter");
  await page.getByRole("option", {name: "День рождения", exact:true}).click();
  await composer.getByText(/В дату рождения из карточки/).waitFor();
  await composer.getByRole("button", {name: "Проверить аудиторию"}).press("Enter");
  await composer.getByRole("button", {name:"Сохранить выключенным"}).waitFor();
  assert.equal(await composer.locator("#growth-launch").count(), 0);
  await page.keyboard.press("Escape");
  await composer.locator("#campaign-leave:focus").waitFor();
  await composer.getByRole("button", {name: "Отбросить", exact: true}).press("Enter");
  await page.locator("#segment-campaign:focus").waitFor();
  await page.keyboard.press("Escape");
  await page.locator("#crm-card").waitFor({ state: "detached" });
  for (const width of [1440, 840, 390]) {
    await page.setViewportSize({ width, height: 800 });
    const row = page.locator("#crm-directory tbody tr").first();
    const headings = await page.locator("#crm-directory thead th").allTextContents();
    assert.ok(headings.length > 1);
    assert.deepEqual(await row.locator("td").evaluateAll(cells => cells.map(cell => cell.dataset.label)),
      headings.map(text => text.trim()));
    assert.equal(await page.locator(".work-shell > .work-workspace #crm-directory").count(), 1);
    for (const theme of ["dark", "light"]) {
      await page.evaluate(value => { document.documentElement.dataset.theme = value; }, theme);
      assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), theme + " " + width);
      assert.equal(await row.evaluate(el => getComputedStyle(el).display), width === 1440 ? "table-row" : "grid");
      const action = page.locator("#crm-edit-inactive");
      await action.focus();
      assert.ok(await action.evaluate(el => el.matches(":focus-visible") &&
        (parseFloat(getComputedStyle(el).outlineWidth) > 0 || getComputedStyle(el).boxShadow !== "none")));
    }
    if (width < 1440) {
      const panel = page.locator(".work-card.crm-directory");
      assert.equal(await panel.evaluate(el => getComputedStyle(el).backgroundColor), "rgba(0, 0, 0, 0)");
      assert.equal(await panel.evaluate(el => getComputedStyle(el).boxShadow), "none");
    }
  }

  async function openSettings(url, width, selector, title, active) {
    await page.setViewportSize({ width, height: 800 });
    await page.goto(url);
    await page.locator(".phx-connected header .work-button", {hasText:"Настройки"}).waitFor();
    assert.equal(await page.locator(selector).count(), 0);
    const settings = page.locator("header").getByRole("link", {name:"Настройки", exact:true});
    await settings.press("Enter");
    await page.locator(".phx-connected " + selector).first().waitFor({state:"attached"});
    assert.equal((await page.locator("header h1").innerText()).trim(), title);
    const current = page.locator("header #branch-settings-tabs a[aria-current=page]");
    await current.waitFor();
    assert.equal((await current.textContent()).trim(), active);
    const back = page.locator("header ritmica-rail-toggle").getByRole("link", {name:"Все настройки", exact:true});
    await back.waitFor();
    assert.equal((await back.innerText()).trim(), "");
    assert.equal(await back.getAttribute("title"), "Все настройки");
    const appearance = link => link.evaluate(el => {
      const style = getComputedStyle(el);
      return [style.width, style.height, style.border, style.borderRadius, style.backgroundColor];
    });
    assert.deepEqual(await appearance(back), await appearance(page.locator("header [data-journal-rail]")));
    assert.equal(new URL(page.url()).searchParams.get("branch"), new URL(url, page.url()).searchParams.get("branch"));
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  }
  for (const width of [390, 1440]) {
    await openSettings(process.env.NOTICES, width, "#notify-edit-reminder", "Настройки уведомлений", "Каналы и события");
    const reminder = page.locator("#notify-edit-reminder");
    await reminder.press("Enter");
    const notification = page.locator("#notify-rule-dialog:modal");
    await notification.locator("#notify-form-reminder").waitFor();
    await notification.locator("#notify-rule-title:focus").waitFor();
    await page.keyboard.press("Escape");
    await notification.waitFor({state:"detached"});
    await page.locator("#notify-edit-reminder:focus").waitFor();
    await reminder.press("Enter");
    await notification.locator("#notify-rule-title:focus").waitFor();
    const hours = notification.locator("#notify-reminder-hours");
    const leaveRule = page.locator("#notify-rule-leave:modal");
    const originalHours = await hours.inputValue();
    await hours.fill("721");
    await hours.press("Escape");
    await leaveRule.locator("[data-save]:focus-visible").waitFor();
    assert.ok(await leaveRule.evaluate(el => el.scrollWidth <= el.clientWidth));
    await page.keyboard.press("Escape");
    await notification.locator("#notify-reminder-hours:focus").waitFor();
    await hours.press("Escape");
    await leaveRule.locator("[data-save]").press("Enter");
    await notification.locator("#notify-reminder-hours:invalid:focus").waitFor();
    await hours.fill(width === 390 ? "42" : "43");
    await hours.press("Escape");
    await leaveRule.locator("[data-stay]").press("Enter");
    await notification.locator("#notify-reminder-hours:focus").waitFor();
    await hours.press("Escape");
    await leaveRule.locator(width === 390 ? "[data-discard]" : "[data-save]").press("Enter");
    await notification.waitFor({state:"detached"});
    await page.locator("#notify-edit-reminder:focus").waitFor();
    await reminder.press("Enter");
    await notification.locator("#notify-rule-title:focus").waitFor();
    assert.equal(await hours.inputValue(), width === 390 ? originalHours : "43");
    await page.keyboard.press("Escape");
    await page.locator("#notify-edit-reminder:focus").waitFor();
    const branch = new URL(page.url()).searchParams.get("branch");
    await page.locator("header .settings-back").press("Enter");
    await page.locator(".phx-connected #setting-notification_rules").waitFor();
    assert.equal(new URL(page.url()).searchParams.get("branch"), branch);
    assert.equal(await page.locator("header .settings-back").count(), 0);
    await openSettings(process.env.CAMPAIGNS, width, "[phx-click=channel]", "Настройки уведомлений", "Маркетинговые рассылки");
    await openSettings(process.env.CHECKOUT, width, "[id^=finance-row-]", "Настройки финансов", "Предоплата услуг");
    const configure = page.locator("[id^=finance-row-]").first();
    await configure.press("Enter");
    await page.locator("#finance-sheet:modal #finance-policy").waitFor();
    await page.keyboard.press("Escape");
    await page.locator("[id^=finance-row-]:focus").waitFor();
  }

  for (const [url, width, field, amount] of [
    [process.env.CERTIFICATES, 390, "nominal", "2000"],
    [process.env.PASSES, 1440, "visits", "5"],
  ]) {
    await openSettings(url, width, "#finance-open-type", "Настройки лояльности", field === "nominal" ? "Виды сертификатов" : "Виды абонементов");
    await page.locator("#finance-issued").press("Enter");
    await page.locator(".phx-connected #finance-open-issue").waitFor();
    assert.equal(new URL(page.url()).pathname, url.split("?")[0]);
    for (const w of [760, 761, width]) {
      await page.setViewportSize({width: w, height: 800});
      assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    }
    const back = page.locator("header").getByRole("link", {name:"Настройки", exact:true});
    await back.click();
    await page.locator(".phx-connected #finance-open-type").waitFor();
    const create = page.locator("#finance-open-type");
    await create.focus();
    await create.press("Enter");
    const form = page.locator("#finance-sheet:modal #finance-type-form");
    const submit = form.locator('button[type="submit"]');
    await submit.click();
    await form.locator('[name="values[name]"]:invalid[aria-invalid=true]:focus').waitFor();
    await form.locator('[name="values[name]"]').fill("Подарок");
    await form.locator(`[name="values[${field}]"]`).fill(amount);
    assert.equal(await form.evaluate(el => new FormData(el).get("values[service]")), "");
    await submit.click();
    const table = page.locator("#benefit-types");
    await table.getByText("Подарок", { exact: true }).first().waitFor();
    await page.locator('[id^="finance-edit-type-"]').click();
    const toggle = form.locator('input[role=switch][name="values[branch_enabled]"]');
    assert.ok(await toggle.isChecked());
    await toggle.uncheck();
    await submit.click();
    await table.getByText("Выключен").waitFor();
    await page.reload();
    await page.locator(".phx-connected").first().waitFor();
    await table.getByText("Выключен").waitFor();
    assert.equal(await table.locator("[role=switch]").count(), 0);
  }
  await page.goto(process.env.TEAM);
  await page.locator(".phx-connected #team-table").waitFor();
  const row = page.locator("#team-table tbody tr").first();
  await row.locator("th[scope=row] .team-open > span:last-child").evaluate(name => {
    name.textContent = "Александра Константинопольская ".repeat(4);
  });
  for (const width of [390, 760, 761, 762, 763, 768, 900, 901, 1440]) {
    await page.setViewportSize({ width, height: 900 });
    const dimensions = await row.evaluate(tr => {
      const table = tr.closest("table");
      const heading = getComputedStyle(table.querySelector("thead th"));
      const button = tr.querySelector(".team-more").getBoundingClientRect();
      return {
        available: table.parentElement.clientWidth,
        mode: getComputedStyle(tr).display,
        heading: [heading.fontSize, heading.fontWeight],
        padding: [...tr.cells].map(cell => getComputedStyle(cell).padding),
        fits: table.offsetWidth <= table.parentElement.clientWidth &&
          button.right <= tr.getBoundingClientRect().right + 1 &&
          tr.querySelector(".team-open").getBoundingClientRect().right <= button.left
      };
    });
    assert(dimensions.fits, JSON.stringify({width, dimensions}));
    assert.equal(dimensions.mode, dimensions.available > 760 ? "table-row" : "grid");
    if (dimensions.available > 760) {
      assert.deepEqual(dimensions.heading, ["12.75px", "600"]);
      assert(dimensions.padding.every(value => value === "12px 12.75px"));
    }
    const more = row.locator(".team-more");
    if ([390, 1440].includes(width)) await checkMenu(more, /^team-actions-/);
    await more.press("Enter");
    await row.locator(".team-action-popover:popover-open").waitFor();
    await page.keyboard.press("Escape");
    assert(await more.evaluate(el => el.matches(":focus-visible")));
  }
  const trainer = page.locator("#team-table tbody tr").filter({hasText: "Trainer"}).first();
  await trainer.locator(".team-more").click();
  await trainer.getByText("Открыть карточку").click();
  await page.locator(".phx-connected #staff-more").waitFor();
  for (const width of [1440, 390]) {
    await page.setViewportSize({width, height: 900});
    await checkMenu(page.locator("#staff-more"), /^staff-actions$/, /^Действия$/);
  }
  await checkDayCards(page);
  assert.deepEqual(errors, []);
} finally {
  await browser.close();
}

async function checkDayCards(day) {
  await day.goto(process.env.LOCATION + "/day-overview");
  const grid = day.locator(".branch-day-grid");
  await day.locator(".phx-connected .branch-day-grid").waitFor();
  const [filled, empty] = JSON.parse(process.env.DAY_CARDS);
  await day.setViewportSize({width: 390, height: 900});
  await grid.evaluate((el, markup) => {
    el.innerHTML = markup;
    el.querySelector("caption").style.cssText = "box-sizing:border-box;width:12px;height:416px";
  }, filled);
  assert.ok(await day.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await assert.rejects(grid.locator(".branch-day-table").evaluateAll(checkDayTables),
    /Invalid caption at 390: 12×416/);

  // Render the actual component with fixed rows independent of the current time.
  for (const html of [filled, empty]) {
    await grid.evaluate((el, markup) => { el.innerHTML = markup; }, html);
    for (const width of [390, 640, 641, 760, 761, 768, 1280, 1440, 1920]) {
      await day.setViewportSize({width, height: 900});
      for (const theme of ["light", "dark"]) {
        await day.evaluate(value => { document.documentElement.dataset.theme = value; }, theme);
        if (html === empty) {
          assert.equal(await grid.locator(".branch-day-empty:visible").count(), 3);
          assert.equal(await grid.locator("table").count(), 0);
          continue;
        }
        const tables = grid.locator(".branch-day-table");
        assert.equal(await tables.count(), 4);
        assert.equal(await grid.locator("caption").count(), 2);
        await tables.evaluateAll(checkDayTables);
      }
    }
  }
}

function checkDayTables(elements) {
  for (const table of elements) {
    const body = table.tBodies[0];
    const caption = table.caption;
    if (caption) {
      const range = document.createRange();
      range.selectNodeContents(caption);
      if (Math.abs(caption.offsetWidth - body.offsetWidth) > 1 ||
          caption.offsetHeight > 56 || range.getClientRects().length !== 1 ||
          caption.getBoundingClientRect().bottom > body.rows[0].getBoundingClientRect().top + 1) {
        throw Error(`Invalid caption at ${innerWidth}: ${caption.offsetWidth}×${caption.offsetHeight}`);
      }
    }
    const mobile = table.closest(".data-table-scroll").clientWidth <= 760;
    const header = getComputedStyle(table.tHead);
    const clipped = header.position === "absolute" && header.clipPath === "inset(50%)" &&
      header.overflow === "hidden";
    if (clipped !== mobile) throw Error(`Unexpected day header at ${innerWidth}`);
    const rows = mobile ? body.rows : table.rows;
    for (const row of rows) {
      const boxes = [];
      const bounds = row.getBoundingClientRect();
      for (const cell of row.cells) {
        const box = cell.getBoundingClientRect();
        if (box.width <= 0 || box.left < bounds.left - 1 || box.right > bounds.right + 1 ||
            cell.scrollWidth > cell.clientWidth + 1 ||
            boxes.some(other => Math.min(box.right, other.right) - Math.max(box.left, other.left) > 1 &&
              Math.min(box.bottom, other.bottom) - Math.max(box.top, other.top) > 1)) {
          throw Error(`Invalid day cell at ${innerWidth}: ${row.rowIndex}/${cell.cellIndex}`);
        }
        boxes.push(box);
      }
      const [time, name] = row.cells;
      if (getComputedStyle(row).display !== (mobile ? "grid" : "table-row") ||
          (mobile && (time.offsetWidth !== name.offsetWidth || time.offsetLeft <= name.offsetLeft)) ||
          (!mobile && time.offsetWidth !== 7 * parseFloat(getComputedStyle(document.documentElement).fontSize)) ||
          row.scrollWidth > row.clientWidth + 1) {
        throw Error(`Invalid row in ${table.closest("section").id} at ${innerWidth}`);
      }
      for (const cell of row.querySelectorAll("[data-label]")) {
        const content = getComputedStyle(cell, "::before").content;
        if (content !== (mobile ? JSON.stringify(cell.dataset.label) : "none")) {
          throw Error(`Unexpected label ${content} at ${innerWidth}`);
        }
      }
    }
  }
}
