import assert from "node:assert/strict";
import {chromium} from "playwright-core";

const browser = await chromium.launch({channel: "chrome", args:["--no-proxy-server","--host-resolver-rules=MAP *.ritmica.local 127.0.0.1"]});
const url = "http://localhost:4000";
const page = await browser.newPage({baseURL: url, viewport:{width:1440,height:900}});
page.setDefaultTimeout(5000);
const errors = [];
page.on("pageerror", e => errors.push(e.message));
await page.context().addCookies([{url, name: "_ritmica_work", value: process.env.COOKIE}]);
const dialog = page.locator("#location-leave[open]");
const rules = page.locator("header .booking-tabs a[href*='/availability']");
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
try {
  await page.goto(process.env.EDITOR);
  await page.locator(".phx-connected #publication-settings").waitFor();
  await checkLayout(page);
  const tabs = page.locator("header .header-tabs.booking-tabs");
  assert.equal(await tabs.getByRole("link").count(), 3);
  assert.equal(await tabs.locator("svg").count(), 0);
  assert(await tabs.evaluate(nav => nav.scrollWidth <= nav.clientWidth));
  await rules.hover();
  const lines = await tabs.evaluate(nav => {
    const active = nav.querySelector("a[aria-current=page]");
    const hovered = nav.querySelector("a:hover");
    return [active, hovered].map(link => {
      const line = getComputedStyle(link, "::after");
      return {height: line.height, color: line.backgroundColor, background: getComputedStyle(link).backgroundColor};
    });
  });
  assert.deepEqual(lines.map(line => line.height), ["2px", "1px"]);
  assert.notEqual(lines[0].color, lines[1].color);
  assert.equal(lines[1].background, "rgba(0, 0, 0, 0)");
  await page.setViewportSize({width:390, height:850});
  await page.locator("#booking-related").getByRole("link", {name:"Адрес и карта", exact:true}).press("Enter");
  await page.locator('[id^="branch-location-"]:focus').waitFor();
  assert.match(new URL(page.url()).hash, /^#branch-location-\d+$/);
  assert.equal(await page.locator('[aria-controls^="branch-location-"][aria-current="location"]').count(), 1);
  await page.getByRole("link", {name:"Вернуться в онлайн-запись"}).press("Enter");
  await page.locator(".phx-connected #publication-settings").waitFor();
  const profile = page.locator("#booking-related").getByRole("link", {name:"Профиль компании"});
  await profile.press("Enter");
  await page.locator("#editor-organization-new").waitFor();
  assert.equal(await tabs.count(), 0);
  await page.getByRole("link", {name:"Вернуться в онлайн-запись"}).press("Enter");
  await page.locator("#booking-related a:focus", {hasText:"Профиль компании"}).waitFor();
  await tabs.getByRole("link", {name:"Языки"}).press("Enter");
  await tabs.locator('a[aria-current=page]', {hasText:"Языки"}).waitFor();
  assert(await tabs.evaluate(nav => {
    const rect = nav.getBoundingClientRect();
    const item = nav.querySelector("[aria-current=page]").getBoundingClientRect();
    return item.left >= rect.left - 1 && item.right <= rect.right + 1;
  }), "active header tab is visible on mobile");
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
  assert.equal(await page.locator("#location-visible, .booking-tabs, #publication-settings, #location-preview-trigger").count(), 0);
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
  await page.locator(".booking-tabs").getByRole("link", {name:"Языки"}).click();
  await page.getByRole("heading", {name:"Настройки онлайн-записи", exact:true}).waitFor();
  await page.locator(".booking-tabs a[aria-current=page]", {hasText:"Языки"}).waitFor();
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
  await page.locator("header #booking-tabs.header-tabs a[aria-current=page]", {hasText:"Языки"}).waitFor();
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
  await page.getByRole("link",{name:"Настройки локации"}).click();
  const telegram = page.locator('form[id^=editor-branch] [name=telegram_url]');
  await telegram.fill("https://vk.com/wrong");
  await page.locator('form[id^=editor-branch] button[type=submit]').first().click();
  await page.getByText("Укажите HTTPS-ссылку на страницу в этом сервисе.").waitFor();
  await telegram.fill("https://t.me/central");
  const translate = page.getByRole("button",{name:"Перевод на английский · Название",exact:true});
  await translate.focus();
  await page.keyboard.press("Enter");
  const field = page.locator('[name="translations[en][name]"]');
  await field.fill("Central studio");
  await translate.press("Space");
  await field.waitFor({state:"hidden"});
  await translate.press("Enter");
  assert.equal(await field.inputValue(),"Central studio");
  await page.locator('form[id^=editor-branch] button[type=submit]').first().click();
  await page.getByText("Сохранено.",{exact:true}).first().waitFor();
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
  await rules.focus();
  await page.keyboard.press("Enter");
  await dialog.locator("[data-stay]").click();
  await page.locator("header .booking-tabs a[href*='/availability']:focus").waitFor();
  await rules.click();
  await dialog.locator("[data-discard]").click();
  const step = page.locator('[name=booking_step_minutes]');
  await page.locator("form[id^=editor-availability] [name=cancellation_notice_minutes]").waitFor();
  await step.fill("-1");
  await page.locator("header .booking-tabs a", {hasText:"Страница"}).click();
  await dialog.locator("[data-save]").click();
  await page.locator('form[id^=editor-availability] [aria-invalid=true]').first().waitFor();
  assert.equal(await step.inputValue(), "-1");
  await page.locator("header .booking-tabs a", {hasText:"Страница"}).click();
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
  await rules.click();
  await dialog.locator("[data-stay]").click();
  await page.locator("header .booking-tabs a[href*='/availability']:focus").waitFor();
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  assert.deepEqual(errors, []);
} catch (error) {
  console.error(page.url(), errors, (await page.locator("main").innerText()).slice(0,350));
  throw error;
} finally {
  await browser.close();
}
