import assert from "node:assert/strict";
import {mkdir} from "node:fs/promises";
import {join} from "node:path";
import {chromium} from "playwright-core";

const browser = await chromium.launch({channel: "chrome", args:["--no-proxy-server","--host-resolver-rules=MAP *.ritmica.local 127.0.0.1"]});
const url = "http://localhost:4000";
const page = await browser.newPage({baseURL: url, viewport:{width:1440,height:900}});
page.setDefaultTimeout(5000);
const errors = [];
page.on("pageerror", e => errors.push(e.message));
await page.context().addCookies([{url, name: "_ritmica_work", value: process.env.COOKIE}]);
const dialog = page.locator("#location-leave[open]");
const rules = page.locator("#branch-settings-tabs a[href*='/availability']");
const select = page.locator("#publication-settings [role=combobox]").last();
async function checkFocus(target, control) {
  await control.focus();
  await target.keyboard.press("Tab");
  await target.keyboard.press("Shift+Tab");
  assert(await control.evaluate(el => {
    const css = getComputedStyle(el);
    return el.matches(":focus-visible") &&
      (parseFloat(css.outlineWidth) > 0 || css.boxShadow !== "none");
  }), "Keyboard focus on " + control + ", focused " +
    await target.evaluate(() => document.activeElement.tagName + "." + document.activeElement.className));
}

async function checkLayout(target) {
  const viewport = target.viewportSize();
  for (const theme of ["light", "dark"]) {
    await target.evaluate(theme => {
      if (document.body.classList.contains("booking-body"))
        document.body.classList.toggle("booking-dark", theme === "dark");
      else document.documentElement.dataset.theme = theme;
    }, theme);
    for (const width of [320, 390, 768, 1440]) {
      await target.setViewportSize({width, height: 850});
      for (const size of ["", "200%"]) {
        const overflow = await target.evaluate(async size => {
          document.documentElement.style.fontSize = size;
          await document.fonts.ready;
          return document.documentElement.scrollWidth - innerWidth;
        }, size);
        assert(overflow <= 0, target.url() + " " + [theme, width, size, overflow].join(" "));
      }
    }
  }
  await target.evaluate(() => document.documentElement.style.removeProperty("font-size"));
  await target.setViewportSize(viewport);
}

async function change() {
  await select.click();
  await page.locator('[data-filter-select-option="Курсы"]:visible').click();
  await page.locator("#publication-settings[data-dirty]").waitFor();
}
async function switchBranch() {
  await page.locator(".work-branch-trigger").click();
  await page.locator(`#work-branch-menu [data-workspace-option="${process.env.OTHER}"]`).click();
  await dialog.waitFor();
}
async function verifyBookingCheck() {
  const trigger = page.locator("#booking-check-trigger");
  const check = page.locator("#booking-check-dialog");
  const day = check.locator("#booking-check-day");
  const submit = check.getByRole("button", {name: "Проверить время", exact: true});
  const result = check.locator("#booking-check-answer");
  const screenshots = process.env.STAGE06_SCREENSHOTS;
  const viewport = page.viewportSize();
  const previousTheme = await page.locator("html").getAttribute("data-theme");

  async function setDate(date) {
    await day.fill(date);
    await submit.waitFor();
  }

  assert.equal(await page.locator("main #booking-readiness").count(), 0);
  await page.locator("#booking-status-and-link #booking-check-trigger").waitFor();
  await trigger.press("Enter");
  await check.locator("#booking-check-title:focus").waitFor();
  const services = check.locator("#booking-check-service");
  const serviceToggle = services.getByRole("combobox");
  const serviceList = services.getByRole("listbox");
  await checkFocus(page, serviceToggle);
  await serviceToggle.press("ArrowDown");
  await serviceList.waitFor();
  await page.keyboard.press("Escape");
  await serviceList.waitFor({state: "hidden"});
  await services.locator('[role="combobox"]:focus[aria-expanded=false]').waitFor();
  await page.locator("#booking-check-dialog:modal").waitFor();
  await serviceToggle.press("ArrowDown");
  await serviceList.locator('input:checked:focus').waitFor();
  await page.keyboard.press("Enter");
  await serviceList.waitFor({state: "hidden"});
  assert.equal(await serviceToggle.locator(".select-value").getAttribute("data-content"), "Pilates");
  await setDate(process.env.CHECK_DAY);
  await submit.press("Enter");
  await result.getByRole("heading", {name: "Запись доступна", exact: true}).waitFor();
  await result.getByText("Pilates", {exact: true}).waitFor();
  await checkLayout(page);
  if (screenshots) {
    await mkdir(screenshots, {recursive: true});
    for (const [width, height] of [[1440, 900], [390, 844]]) {
      await page.setViewportSize({width, height});
      for (const theme of ["light", "dark"]) {
        await page.evaluate(theme => {
          document.documentElement.dataset.theme = theme;
          return document.fonts.ready.then(() => undefined);
        }, theme);
        await page.screenshot({
          path: join(screenshots, `check-${theme}-${width}.jpg`),
          animations: "disabled", type: "jpeg", quality: 86, scale: "css"
        });
      }
    }
  }
  await page.setViewportSize(viewport);
  await page.evaluate(theme => { document.documentElement.dataset.theme = theme; }, previousTheme);

  const alternate = new Date(process.env.CHECK_DAY + "T12:00:00Z");
  alternate.setUTCDate(alternate.getUTCDate() + 1);
  await setDate(alternate.toISOString().slice(0, 10));
  await result.waitFor({state: "detached"});
  await submit.press("Enter");
  await result.getByRole("heading", {name: "На эту дату времени нет", exact: true}).waitFor();
  const repair = result.getByRole("link", {name: "Открыть услугу", exact: true});
  const href = new URL(await repair.getAttribute("href"), url);
  assert.equal(href.searchParams.get("via"), "booking");
  assert.match(href.searchParams.get("service_info"), /^\d+$/);
  await repair.press("Enter");
  const service = page.locator("#service-info:modal");
  await service.waitFor();
  await page.keyboard.press("Escape");
  await service.waitFor({state: "hidden"});
  await page.getByRole("link", {name: "Вернуться в онлайн-запись"}).press("Enter");
  await check.locator("#booking-check-title:focus").waitFor();
  assert.equal(await day.inputValue(), alternate.toISOString().slice(0, 10));
  await submit.press("Enter");
  await result.getByRole("heading", {name: "На эту дату времени нет", exact: true}).waitFor();
  const staffRepair = result.getByRole("link", {name: "Открыть исполнителя", exact: true});
  const staffHref = new URL(await staffRepair.getAttribute("href"), url);
  assert.equal(staffHref.searchParams.get("via"), "booking");
  assert.match(staffHref.searchParams.get("staff_info"), /^performer-\d+$/);
  await staffRepair.press("Enter");
  const staffDrawer = page.locator("#staff-info:modal");
  await staffDrawer.getByRole("link", {name: "Редактировать", exact: true}).press("Enter");
  const staffEdit = page.locator("#staff-edit-dialog:modal");
  await staffEdit.locator('[name=position]').fill("Инструктор пилатеса");
  await staffEdit.getByRole("button", {name: "Сохранить", exact: true}).click();
  await staffEdit.waitFor({state: "hidden"});
  await page.locator(".staff-profile-header").getByText("Инструктор пилатеса", {exact: true}).waitFor();
  await page.locator(".admin-page-heading").getByRole("link", {name: "Назад", exact: true}).press("Enter");
  await check.locator("#booking-check-title:focus").waitFor();
  assert.equal(await day.inputValue(), alternate.toISOString().slice(0, 10));
  assert.equal(await serviceToggle.locator(".select-value").getAttribute("data-content"), "Pilates");
  await setDate(process.env.CHECK_DAY);
  await submit.press("Enter");
  await result.getByRole("heading", {name: "Запись доступна", exact: true}).waitFor();
  await page.keyboard.press("Escape");
  await check.waitFor({state: "detached"});
  await page.locator("#booking-check-trigger:focus").waitFor();
  await page.locator("#booking-readiness-title", {hasText: "Запись доступна"}).waitFor();
}

try {
  await page.goto(process.env.EDITOR);
  await page.locator(".phx-connected #publication-settings").waitFor();
  await checkLayout(page);
  const tabs = page.locator("#branch-settings-tabs");
  assert.deepEqual(await tabs.getByRole("link").allTextContents().then(labels => labels.map(label => label.trim())), [
    "Страница", "Правила записи и отмены", "Языки"
  ]);
  assert.equal(await page.locator("header #branch-settings-tabs").count(), 1);
  await page.setViewportSize({width:390, height:850});
  await page.locator("#booking-related").getByRole("link", {name:"Адрес и карта", exact:true}).press("Enter");
  await page.locator('[id^="branch-location-"]:focus').waitFor();
  assert.match(new URL(page.url()).hash, /^#branch-location-\d+$/);
  assert.equal(await page.locator('[aria-controls^="branch-location-"][aria-selected="true"]').count(), 1);
  await page.getByRole("link", {name:"Вернуться в онлайн-запись"}).press("Enter");
  await page.locator(".phx-connected #publication-settings").waitFor();
  const profile = page.locator("#booking-related").getByRole("link", {name:"Профиль компании"});
  await profile.focus();
  await profile.and(page.locator(":focus")).waitFor();
  await profile.press("Enter");
  const companyForm = page.locator("#editor-organization-new");
  await companyForm.waitFor();
  assert.equal(await companyForm.locator(".form-save-bar").count(), 0);
  const companyName = companyForm.locator("input[name=name]");
  const previousName = await companyName.inputValue();
  await companyName.fill("Новая студия");
  await companyName.press("Enter");
  await companyForm.locator(".settings-control .saved").waitFor();
  await page.locator("[phx-click=undo-studio]").click();
  await page.waitForFunction(([input, name]) => input.value === name, [await companyName.elementHandle(), previousName]);
  assert.equal(await tabs.getByRole("link", {name:"Страница", exact:true}).count(), 0);
  await page.getByRole("link", {name:"Вернуться в онлайн-запись"}).press("Enter");
  await page.locator("#booking-related a:focus", {hasText:"Профиль компании"}).waitFor();
  await tabs.getByRole("link", {name:"Языки"}).press("Enter");
  await tabs.locator('a[aria-current=page]', {hasText:"Языки"}).waitFor();
  await tabs.getByRole("link", {name:"Страница"}).click();
  await page.locator(".phx-connected #publication-settings").waitFor();
  await page.setViewportSize({width:1440, height:900});
  const addressToggle = page.locator("#location-address-visible");
  await checkFocus(page, addressToggle);
  for (const shown of [false, true]) {
    await addressToggle.press("Space");
    await page.locator(`#location-address-visible[aria-checked=${shown}]`).waitFor();
    await page.getByRole("button", {name:"Сохранить", exact:true}).click();
    await page.locator(`#location-navigation:not([data-unsaved]) #location-address-visible[aria-checked=${shown}]`).waitFor();
  }
  const toggle = page.locator("#location-visible");
  await checkFocus(page, toggle);
  await page.keyboard.press("Space");
  await page.locator('#location-visible[aria-checked=false]').waitFor();
  await page.getByRole("button", {name:"Сохранить", exact:true}).click();
  await page.locator("#location-navigation:not([data-unsaved]) #location-visible[aria-checked=false]").waitFor();
  await page.goto(process.env.EDITOR.replace("/settings/online-booking", "/online-booking"));
  await page.locator(".phx-connected #configure-booking").waitFor();
  await page.getByText("Запись выключена", {exact:true}).waitFor();
  assert.equal(await page.locator("#location-visible, #branch-settings-tabs, #publication-settings, #location-preview-trigger").count(), 0);
  await checkLayout(page);
  const link = await page.locator("#publication-link").inputValue();
  assert.equal(await page.getByRole("link", {name:"Открыть", exact:true}).getAttribute("href"), link);
  await page.context().grantPermissions(["clipboard-read", "clipboard-write"], {origin:url});
  await page.locator("[data-copy-field=publication-link]").click();
  await page.getByText("Скопировано.", {exact:true}).waitFor();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), link);
  const guest = await browser.newPage();
  guest.setDefaultTimeout(5000);
  const direct = new URL(link);
  direct.protocol = "http:";
  direct.port = "4000";
  await guest.goto(direct.href);
  await guest.getByText("Сейчас записаться нельзя").waitFor();
  await page.locator("#configure-booking").press("Enter");
  await page.locator(".phx-connected #publication-settings").waitFor();
  await toggle.click();
  await page.locator('#location-visible[aria-checked=true]').waitFor();
  await page.getByRole("button", {name:"Сохранить", exact:true}).click();
  await page.locator("#location-navigation:not([data-unsaved]) #location-visible[aria-checked=true]").waitFor();
  await verifyBookingCheck();
  await guest.goto(direct.href + "?history=1");
  await guest.getByRole("button", {name:"Записаться · Pilates"}).waitFor();
  await checkLayout(guest);
  await checkFocus(guest, guest.getByRole("button", {name:"Записаться · Pilates"}));
  await guest.getByRole("button", {name:"Записаться · Pilates"}).press("Enter");
  await guest.getByRole("button", {name:"Найти ближайшее время"}).click();
  await guest.locator(".visit-times button").first().click();
  const checkout = guest.locator(".booking-contacts");
  await checkout.waitFor();
  await checkout.getByText("Нажимая „Записаться“, вы подтверждаете указанные данные и условия записи", {exact:true}).waitFor();
  assert.deepEqual(await checkout.locator("[name]").evaluateAll(rows => rows.map(row => row.name)), ["name","phone","comment"]);
  assert.doesNotMatch(await guest.locator("main").innerText(), /Войти|Мои записи|Подтвердите контакт/);
  await checkLayout(guest);
  const submit = checkout.locator("button[type=submit]");
  await submit.click();
  await checkout.locator("[name=name]:focus[aria-invalid=true]").waitFor();
  await checkout.locator("[name=name]").fill("Guest");
  await checkout.locator("[name=phone]").pressSequentially("9991234579");
  await checkout.locator("[name=comment]").fill("Private");
  await submit.click();
  await guest.getByText("Вы записаны",{exact:true}).waitFor();
  assert.doesNotMatch(guest.url(), /Guest|9991234579|Private/);
  await guest.reload();
  await guest.getByRole("button", {name:"Записаться · Pilates"}).waitFor();
  await page.locator("#branch-settings-tabs").getByRole("link", {name:"Языки"}).click();
  await page.getByRole("heading", {name:"Настройки онлайн-записи", exact:true}).waitFor();
  await page.locator("#branch-settings-tabs a[aria-current=page]", {hasText:"Языки"}).waitFor();
  await page.locator("#workplace-sidebar").getByRole("link", {name:"Настройки", exact:true}).click();
  const languages = page.getByRole("navigation", {name:"Разделы настроек"}).getByRole("link", {name:"Языки", exact:true});
  await languages.waitFor();
  assert.equal(await page.locator("main nav h2 a", {hasText:"Онлайн-запись"}).count(), 0);
  await page.locator("#booking-settings-page").press("Enter");
  await page.locator(".phx-connected #publication-settings").waitFor();
  assert.equal(await page.locator("header .work-back-link").count(), 0);
  await page.locator("#workplace-sidebar").getByRole("link", {name:"Настройки", exact:true}).click();
  await page.locator("#booking-settings-page:focus").waitFor();
  assert.equal(await page.locator("#booking-languages").count(), 0);
  await languages.press("Enter");
  await page.locator("#branch-settings-tabs a[aria-current=page]", {hasText:"Языки"}).waitFor();
  assert.equal(await page.locator("header .work-back-link").count(), 0);
  assert.equal(await tabs.count(), 1);
  await page.getByText("Русский включён всегда.", {exact:true}).waitFor();
  await checkLayout(page);
  const english = page.locator("#booking-languages [role=switch]");
  await english.focus();
  await page.keyboard.press("Space");
  await page.locator('#booking-languages [aria-checked=true]').waitFor();
  await guest.goto(direct.href + "?lang=en");
  await guest.locator('html[lang=en] [data-booking-language]').waitFor();
  await page.goto(process.env.EDITOR);
  await page.locator(".phx-connected #publication-settings").waitFor();
  await page.locator("#booking-related").getByRole("link", {name: "Настройки локации", exact: true}).click();
  const telegram = page.locator('form[id^=editor-branch] [name=telegram_url]');
  assert.equal(await page.locator('[id^="branch-slug-"] a').count(), 0);
  await telegram.fill("https://vk.com/wrong");
  await telegram.press("Enter");
  await page.getByText("Укажите HTTPS-ссылку на страницу в этом сервисе.").waitFor();
  await telegram.fill("https://t.me/central");
  await telegram.press("Tab");
  await page.locator('[id^="branch-telegram_url-"] .saved').waitFor();
  const field = page.locator('[name="translations[en][name]"]');
  await field.fill("Central studio");
  await field.press("Enter");
  await page.locator('[id^="branch-en-"] .saved').waitFor();
  await page.reload();
  await page.locator(".phx-connected").first().waitFor();
  assert.equal(await field.inputValue(), "Central studio");
  await guest.reload();
  await guest.locator('.store-socials a[href="https://t.me/central"]').waitFor();
  await guest.getByText("Central studio",{exact:true}).filter({visible:true}).first().waitFor();
  await guest.close();
  await page.goto(process.env.EDITOR);
  await page.locator(".phx-connected #publication-settings").waitFor();
  await change();
  await switchBranch();
  await page.keyboard.press("Escape");
  await dialog.waitFor({state:"hidden"});
  assert.match(await select.locator(".select-value").getAttribute("data-content"), /Курсы/);
  await page.locator("header .settings-back").press("Enter");
  await dialog.locator("[data-stay]").click();
  await page.locator("header .settings-back:focus").waitFor();
  await rules.focus();
  await page.keyboard.press("Enter");
  await dialog.locator("[data-stay]").click();
  await page.locator("#branch-settings-tabs a[href*='/availability']:focus").waitFor();
  await rules.click();
  await dialog.locator("[data-discard]").click();
  const step = page.locator('[name=booking_step_minutes]');
  await page.locator("form[id^=editor-availability] [name=cancellation_notice_minutes]").waitFor();
  const availability = page.locator("form[id^=editor-availability]");
  assert.equal(await availability.locator(".form-save-bar").count(), 0);
  assert.deepEqual(await availability.locator(".work-unit").allTextContents(), ["мин", "дн.", "мин", "мин"]);
  await checkLayout(page);
  for (const width of [390, 1440]) {
    await page.setViewportSize({width, height: 900});
    const input = await step.boundingBox();
    const unit = await availability.locator(".work-unit").first().boundingBox();
    assert.ok(Math.abs(input.x + input.width - unit.x) < 1);
    assert.ok(Math.abs(input.height - unit.height) < 1);
    assert.ok(unit.x + unit.width <= width);
  }
  const previousStep = await step.inputValue();
  await step.fill(previousStep === "20" ? "15" : "20");
  await step.press("Tab");
  await availability.locator(".settings-control .saved").waitFor();
  await page.locator("[phx-click=undo-studio]").click();
  await page.waitForFunction(([input, value]) => input.value === value, [await step.elementHandle(), previousStep]);
  await step.fill("-1");
  await page.locator("#branch-settings-tabs a", {hasText:"Страница"}).click();
  await dialog.locator("[data-save]").click();
  await page.locator('form[id^=editor-availability] [aria-invalid=true]').first().waitFor();
  assert.equal(await step.inputValue(), "-1");
  await page.locator("#branch-settings-tabs a", {hasText:"Страница"}).click();
  await dialog.locator("[data-discard]").click();
  await page.locator(".phx-connected #publication-settings").waitFor();
  assert.match(await select.locator(".select-value").getAttribute("data-content"), /Услуги/);
  await change();
  await switchBranch();
  await dialog.locator("[data-save]").click();
  await page.waitForURL(u => u.searchParams.get("branch") === process.env.OTHER);
  await page.locator(".phx-connected #publication-settings").waitFor();
  assert.match(await select.locator(".select-value").getAttribute("data-content"), /Услуги/);
  await page.setViewportSize({width:390,height:850});
  await change();
  await rules.press("Enter");
  await dialog.locator("[data-stay]").click();
  await rules.and(page.locator(":focus")).waitFor();
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  assert.deepEqual(errors, []);
} catch (error) {
  console.error(page.url(), errors, (await page.locator("main").innerText()).slice(0,350));
  throw error;
} finally {
  await browser.close();
}
