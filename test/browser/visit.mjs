import assert from "node:assert/strict";
import {chromium} from "playwright-core";

const [, , mode, day] = process.argv;
const browser = await chromium.launch({channel: "chrome"});
const url = "http://localhost:4000/public/visit-" + mode + "/f/visit?booking=1";
const page = await browser.newPage({timezoneId: "America/New_York"});
page.setDefaultTimeout(3000);
const errors = [];
page.on("pageerror", error => errors.push(error.message));
page.on("response", res => { if (res.status() >= 400) console.error(res.status(), res.url()); });
const stage = page.locator("[data-booking-stage]");
const button = name => stage.getByRole("button", {name, exact: true});
async function layout() {
  for (const width of [320, 390, 768, 1440]) {
    await page.setViewportSize({width, height: 844});
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "overflow " + width);
  }
}
try {
  for (const path of mode === "pro" ? ["service", "staff"] : ["master"]) {
    await page.goto(url);
    await button("Записаться · Pilates").waitFor();
    await layout();
    if (path === "staff") {
      await button("Записаться · Анна").click();
      await button("Записаться · Pilates").waitFor();
      assert.equal(await stage.locator("[data-date]").count(), 0);
    }
    await button("Записаться · Pilates").press("Enter");
    await stage.locator("[data-date]").first().waitFor();
    assert.equal(await stage.locator("[data-date]").count(), 8);
    await layout();
    if (path === "service") {
      const days = stage.locator("[data-date]");
      const first = await days.first().getAttribute("data-date");
      assert.deepEqual(await days.evaluateAll(rows => rows.map(row => row.dataset.date)),
        Array.from({length: 8}, (_, i) => new Date(Date.parse(first) + i * 86400000).toISOString().slice(0, 10)));
      await button("Следующие даты").click();
      await stage.locator(".visit-days button").first().waitFor();
      await button("Предыдущие даты").click();
      await button("Анна").click();
      assert.equal(await button("Анна").getAttribute("aria-pressed"), "true");
      await button("Любой специалист").click();
      let release;
      const slow = new Promise(resolve => { release = resolve; });
      const endpoint = "**/availability?view=starts*";
      await page.route(endpoint, async route => {
        await slow;
        await route.fulfill({json: {data: {form_version: -1}}});
      }, {times: 1});
      const sent = page.waitForRequest(endpoint);
      await days.nth(1).click();
      await sent;
      await page.route(endpoint, route => route.abort(), {times: 1});
      await days.nth(2).click();
      release();
      await button("Повторить").click();
      await button("Найти ближайшее время").waitFor();
      assert.equal(await days.nth(2).getAttribute("aria-pressed"), "true");
    }
    await button("Найти ближайшее время").click();
    const times = stage.locator(".visit-times button");
    await times.first().waitFor();
    await layout();
    assert.equal(await stage.locator("[data-date][aria-pressed=true]").getAttribute("data-date"), day);
    if (path === "service") {
      assert.match(await times.first().innerText(), /от 1500/);
      await times.first().click();
      await layout();
      await stage.locator(".booking-choice").filter({hasText: "Ира"}).click();
    } else await times.last().click();
    await stage.locator("[name=name]").fill("Гость");
    await stage.locator("[name=phone]").pressSequentially(path === "staff" ? "9991234569" : "9991234568");
    await layout();
    if (path === "staff") {
      await page.reload();
      await stage.locator("[name=name]").waitFor();
      await stage.locator("[name=name]").fill("Гость");
      await stage.locator("[name=phone]").pressSequentially("9991234569");
      await page.goBack();
      await times.last().click();
      assert.equal(await stage.locator("[name=name]").inputValue(), "Гость");
      for (const error of ["unavailable", "offer_changed"]) {
        await page.route("**/bookings", route => route.fulfill({status: 409, json: {error}}), {times: 1});
        await button("Записаться").click();
        await times.last().waitFor();
        await page.getByText(error === "unavailable" ? /Это время уже заняли/ : /Условия изменились/).waitFor();
        await times.last().click();
        assert.equal(await stage.locator("[name=name]").inputValue(), "Гость");
      }
    }
    if (path === "master") {
      await button("Записаться").click();
      await stage.locator("input[type=checkbox]:required:focus").waitFor();
      assert.equal(await stage.locator("input[type=checkbox]:checked").count(), 0);
      await stage.locator("input[type=checkbox]:required").check();
      let key;
      await page.route("**/bookings", async route => {
        key = route.request().headers()["idempotency-key"];
        const response = await route.fetch();
        assert(response.ok());
        await route.abort();
      }, {times: 1});
      await button("Записаться").click();
      await button("Повторить проверку записи").waitFor();
      const retry = page.waitForRequest("**/bookings");
      await button("Повторить проверку записи").click();
      assert.equal((await retry).headers()["idempotency-key"], key);
    } else await button("Записаться").click();
    await stage.getByText("Вы записаны").waitFor();
    await layout();
  }
  if (mode === "pro") {
    // A provider denial must leave the required contact form unsubmitted.
    await page.route("**/f/visit?booking=1&date=*", async route => {
      const response = await route.fetch();
      const body = (await response.text()).replace(/data-config="([^"]+)"/, (_, value) => {
        const config = JSON.parse(value.replaceAll("&quot;", '"').replaceAll("&amp;", "&"));
        config.content.contact_required = true;
        config.available_login_methods = ["sms"];
        return 'data-config="' + JSON.stringify(config).replaceAll("&", "&amp;").replaceAll('"', "&quot;") + '"';
      });
      await route.fulfill({response, body});
    }, {times: 1});
    await page.route("**/login", route => route.fulfill({json: {data: {token: "test"}}}), {times: 1});
    await page.route("**/login/sms", route => route.fulfill({status: 403, json: {error: "provider_unavailable"}}), {times: 1});
    await page.goto(url + "&date=" + day);
    await button("Записаться · Анна").click();
    await button("Записаться · Pilates").click();
    await stage.locator(".visit-times button").first().click();
    await stage.locator("[name=phone]").pressSequentially("9991234570");
    await button("SMS").click();
    await page.getByText("Канал входа сейчас недоступен.").waitFor();
    await stage.locator("[name=phone]:focus").waitFor();
    assert.equal(await button("Записаться").count(), 0);
    assert.equal(await stage.locator("input[type=checkbox]:checked").count(), 0);
    await page.route("**/payments/status/demo", route => route.fulfill({json: {data: {
      payment_reference: "demo", status: "reconciling", amount_minor: 150000, currency: "RUB"
    }}}));
    await page.evaluate(() => {
      const config = JSON.parse(document.querySelector("#public-booking").dataset.config);
      sessionStorage.setItem("ritmica-booking:" + config.catalog.slug + (config.url?.includes("/f/") ? ":" + config.form_id : "") + ":payment", "demo");
    });
    await page.reload();
    await stage.getByText("Проверяем оплату у провайдера.").waitFor();
    await layout();
    assert.equal(await stage.getByText("Вы записаны").count(), 0);
    await page.route("**/payments/status/demo", route => route.fulfill({json: {data: {
      payment_reference: "demo", status: "released", amount_minor: 150000, currency: "RUB"
    }}}));
    await button("Проверить оплату").click();
    await button("Выбрать другое время").click();
    await button("Записаться · Pilates").waitFor();

    await page.route("**/availability?view=starts*", async route => {
      const version = await page.locator("#public-booking").evaluate(el => JSON.parse(el.dataset.config).version);
      await route.fulfill({json: {data: {form_version: version, starts: [], closed: true}}});
    });
    await page.clock.setFixedTime(new Date("2026-12-31T21:30:00+03:00"));
    await page.goto(url);
    await button("Записаться · Pilates").click();
    await stage.locator("[data-date]").first().waitFor();
    assert.equal(await stage.locator("[data-date]").last().getAttribute("data-date"), "2027-01-07");
    await stage.getByText("В этот день нет приёма").waitFor();
    assert.match(await stage.locator(".visit-month").innerText(), /декабрь — январь/i);
  }
  assert.deepEqual(errors, []);
} catch (error) {
  console.error(await page.locator("body").innerText());
  throw error;
} finally { await browser.close(); }
