import {assertBookingStyles} from "./booking_styles.mjs";
import assert from "node:assert/strict";
import {setTimeout as pause} from "node:timers/promises";
import {chromium} from "playwright-core";

const [, , mode, day] = process.argv;
const browser = await chromium.launch({channel: "chrome", args: ["--enable-unsafe-swiftshader"]});
const url = "http://localhost:4000/public/visit-" + mode + "/f/visit?booking=1";
const page = await browser.newPage({timezoneId: "America/New_York"});
page.setDefaultTimeout(3000);
const errors = [];
page.on("pageerror", error => errors.push(error.message));
page.on("response", res => { if (res.status() >= 400) console.error(res.status(), res.url()); });
let legacyMaps = 0;
let mapRequests = 0;
let mapResponse;
const responses = [];
const photoRequests = [];
const photoRequest = (url, size) => /(?:\/gallery-photo|\/_ritmica_gallery_photo)$/.test(url.pathname) &&
  (!size || url.searchParams.get("size") === String(size));
page.on("request", request => {
  const url = new URL(request.url());
  if (photoRequest(url)) photoRequests.push(url);
});
const mapSources = [
  ["OpenFreeMap", "https://openfreemap.org"],
  ["© OpenMapTiles", "https://www.openmaptiles.org/"],
  ["© OpenStreetMap", "https://www.openstreetmap.org/copyright"]
];
await page.route(/https:\/\/(www|tile)\.openstreetmap\.org\//, route => { legacyMaps++; return route.abort(); });
await page.route("https://tiles.openfreemap.org/styles/bright", async route => {
  mapRequests++;
  if (mapResponse && !await mapResponse) return route.abort();
  await route.fulfill({json: {
    version: 8,
    sources: {fixture: {
      type: "geojson", data: {type: "FeatureCollection", features: []},
      attribution: mapSources.map(([name, href]) => '<a href="' + href + '">' + name + '</a>').join(" · ")
    }},
    layers: [
      {id: "ground", type: "background", paint: {"background-color": "#f0e9df"}},
      {id: "fixture", type: "circle", source: "fixture"}
    ]
  }});
});
page.on("response", response => {
  if (mode === "master" && ["document", "fetch"].includes(response.request().resourceType()))
    responses.push(response.text().catch(() => ""));
});
const stage = page.locator("[data-booking-stage]");
const button = name => stage.getByRole("button", {name, exact: true});
async function layout() {
  for (const width of [320, 390, 768, 1440]) {
    await page.setViewportSize({width, height: 844});
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "overflow " + width);
  }
}
async function checkMapCredits(dialog, selector, sources) {
  const credits = dialog.locator(selector);
  const viewport = page.viewportSize();
  for (const width of [320, 1440]) {
    await page.setViewportSize({width, height: 844});
    for (const [name, href] of sources) {
      const link = credits.getByRole("link", {name, exact: true});
      await link.waitFor();
      assert.equal(await link.getAttribute("href"), href);
    }
    assert.equal(await credits.locator(":is(summary, button):visible").count(), 0);
    assert(await credits.evaluate(strip => {
      const {right, bottom} = strip.getBoundingClientRect();
      const map = strip.closest(".store-map").getBoundingClientRect();
      return Math.abs(map.right - right - 6) < 1 && Math.abs(map.bottom - bottom - 6) < 1 &&
        parseFloat(getComputedStyle(strip).fontSize) <= 10;
    }));
  }
  await page.setViewportSize(viewport);
}
try {
  if (mode === "pro") {
    for (const width of [390, 768, 1280, 1440, 1920]) {
      const sample = await browser.newPage({viewport: {width, height: 844}});
      sample.setDefaultTimeout(5000);
      await sample.goto(url + "&lang=ru");
      await assertBookingStyles(sample);
      const gallery = sample.locator(".store-gallery-open");
      await gallery.waitFor();
      if (width === 768) await sample.locator(".booking-body").evaluate(body => {
        body.classList.add("booking-dark");
        body.style.setProperty("--booking-accent", "#315564");
      });
      await gallery.press("Enter");
      const photo = sample.locator(".store-viewer[open]");
      await photo.waitFor();
      const close = photo.locator(".store-viewer-close:focus-visible");
      await close.waitFor();
      assert.deepEqual(await close.evaluate(el => {
        const dialog = el.closest("dialog");
        return [getComputedStyle(dialog).color, getComputedStyle(dialog, "::backdrop").backgroundColor,
          getComputedStyle(el).color, getComputedStyle(el).outlineColor, getComputedStyle(el).outlineWidth];
      }), ["rgb(255, 255, 255)", "rgba(0, 0, 0, 0.85)", "rgb(255, 255, 255)", "rgb(255, 255, 255)", "2px"]);
      const arrow = photo.locator(".store-gallery-arrow:visible").first();
      assert.deepEqual(await arrow.evaluate(el => [
        getComputedStyle(el).color, getComputedStyle(el, "::before").backgroundColor
      ]), width === 768 ? ["rgb(245, 246, 248)", "rgb(34, 40, 48)"] : ["rgb(24, 32, 42)", "rgb(255, 255, 255)"]);
      await sample.keyboard.press("Escape");
      await sample.locator(".store-gallery-open:focus").waitFor();
      await sample.getByRole("button", {name: "Записаться · Pilates"}).click();
      await sample.getByRole("button", {name: "Анна", exact: true}).click();
      await sample.locator(".visit-summary").getByText(/1\s?500\s*₽/).waitFor();
      await sample.close();
    }
    await page.goto(url + "&lang=ru");
    await button("Записаться · Pilates").click();
    const days = stage.locator("[data-date]");
    await days.nth(1).click();
    const selected = await days.nth(1).getAttribute("data-date");
    await page.getByRole("combobox", {name: "Язык"}).click();
    await page.getByRole("option", {name: "English"}).click();
    await stage.getByRole("heading", {name: "Choose a date and time"}).waitFor();
    assert.equal(await stage.locator("[data-date][aria-pressed=true]").getAttribute("data-date"), selected);
    await page.locator(".booking-utilities").getByRole("button", {name: "Back"}).click();
    await button("Book now · Pilates").waitFor();
    await page.getByRole("combobox", {name: "Language"}).click();
    await page.getByRole("option", {name: "Русский"}).click();
    await button("Записаться · Pilates").waitFor();
  }
  for (const path of mode === "pro" ? ["service", "staff"] : ["master"]) {
    photoRequests.length = 0;
    await page.goto(url.split("?")[0]);
    await stage.locator(".store-gallery-open img[src]").evaluate(img => img.decode());
    assert.equal(await page.locator(".booking-photo-cover img").count(), 0);
    await button("Записаться · Pilates").waitFor();
    await layout();
    assert(await stage.locator(".store-gallery-open img, .store-card img").evaluateAll(images =>
      images.length > 0 && images.every(img => img.draggable === false &&
        !img.dispatchEvent(new DragEvent("dragstart", {bubbles: true, cancelable: true})))));
    await stage.locator(".store-identity-avatar img").evaluate(img => img.decode());
    if (path === "service") await checkLocationGallery();
    if (path === "master") {
      assert.equal(await stage.locator(".store-gallery-arrow, .store-gallery-dots").count(), 0);
    }
    const socials = stage.locator(".store-hero .store-socials a");
    assert.deepEqual(await socials.evaluateAll(links => links.map(a => a.getAttribute("aria-label"))),
      mode === "pro" ? ["Instagram", "VK", "Telegram"] : ["Instagram", "Telegram"]);
    assert.equal(await socials.first().getAttribute("href"), "https://www.instagram.com/studio/");
    await socials.first().focus();
    await page.keyboard.press("Tab");
    assert(await socials.nth(1).evaluate(a => a.matches(":focus-visible") && getComputedStyle(a).outlineWidth !== "0px"));
    assert(await socials.evaluateAll(links => links.every(a => {
      const svg = a.querySelector("svg");
      return a.target === "_blank" && svg.getBBox().width > 0 && getComputedStyle(svg).fill === getComputedStyle(svg).color;
    })));
    if (mode === "pro") {
      await button("Скопировать номер +7 999 123-45-67").waitFor();
      const yandex = stage.getByRole("link", {name: "Открыть в Яндекс", exact: true});
      assert.equal(await yandex.getAttribute("href"), "https://yandex.ru/maps/org/studio/123/");
      const symbol = yandex.locator(".store-yandex-symbol");
      assert.equal(await symbol.evaluate(badge => getComputedStyle(badge).backgroundColor), "rgb(252, 63, 29)");
      assert.equal(await symbol.locator("svg path").evaluate(path => getComputedStyle(path).fill), "rgb(255, 255, 255)");
    }
    if (path === "master") {
      await checkServiceGallery();
      assert.equal(await stage.locator(".store-staff, .store-address").count(), 0);
      await page.context().grantPermissions(["clipboard-read", "clipboard-write"]);
      await button("Скопировать номер +7 999 000-01-23").click();
      await stage.getByText("Скопировано").waitFor();
      assert.equal(await page.evaluate(() => navigator.clipboard.readText()), "+79990000123");
      const mobile = await browser.newPage({hasTouch: true, isMobile: true, viewport: {width: 390, height: 844}});
      try {
        await mobile.goto(url.split("?")[0]);
        assert(await mobile.locator(".store-gallery-open").evaluate(photo => {
          const box = photo.getBoundingClientRect();
          const copy = photo.closest(".store-hero").querySelector(".store-copy").getBoundingClientRect();
          return box.width === box.height && box.bottom < copy.top && box.width === copy.width;
        }));
        const dial = mobile.locator(".store-hero").getByRole("link", {name: "Позвонить +7 999 000-01-23"});
        assert.equal(await dial.getAttribute("href"), "tel:+79990000123");
        await dial.evaluate(link => link.addEventListener("click", event => {
          link.dataset.cancelsDial = String(event.defaultPrevented);
          event.preventDefault();
        }));
        await dial.tap();
        assert.equal(await dial.getAttribute("data-cancels-dial"), "false");
      } finally { await mobile.close(); }
      await stage.locator(".store-works button").first().press("Enter");
      await stage.locator("dialog[open]").getByRole("button", {name: "Записаться"}).waitFor();
      await stage.locator("dialog[open]").waitFor();
      await page.keyboard.press("Escape");
      await stage.locator(".store-works button:focus").waitFor();
      await stage.getByText("Правила").waitFor();
      await stage.locator("[data-all=works]").click();
      await stage.locator(".store-grid button").click();
      await stage.locator("dialog[open]").waitFor();
      await page.keyboard.press("Escape");
      await stage.locator(".store-grid button:focus").waitFor();
      await page.goBack();
      await stage.locator("[data-all=works]:focus").waitFor();
    }
    if (path === "service") {
      assert.equal(legacyMaps, 0);
      assert.equal(await stage.locator(".store-works").count(), 0);
      await stage.locator(".store-map[data-map-state=ready]").waitFor({state: "attached", timeout: 10000});
      const warmRequests = mapRequests;
      assert(warmRequests > 0);
      await button("Открыть карту").press("Enter");
      const dialog = stage.getByRole("dialog", {name: "Место приёма"});
      const canvas = dialog.locator("canvas.maplibregl-canvas");
      await canvas.waitFor();
      const originalCanvas = await canvas.elementHandle();
      await dialog.getByRole("button", {name: "Закрыть"}).and(dialog.locator(":focus")).waitFor();
      assert.equal(await dialog.getByText("Secret-street").count(), 1);
      const yandex = dialog.getByRole("link", {name: "Открыть в Яндекс Картах"});
      await yandex.waitFor();
      assert.equal(await yandex.locator("svg path").first().evaluate(path => getComputedStyle(path).fill),
        "rgb(255, 68, 51)");
      await yandex.hover();
      assert(await yandex.evaluate(link => {
        const style = getComputedStyle(link);
        return style.backgroundColor === "rgba(0, 0, 0, 0)" && style.borderTopWidth === "0px";
      }));
      await checkMapCredits(dialog, ".maplibregl-ctrl-attrib", mapSources);
      await dialog.getByRole("button", {name: "Приблизить карту"}).press("Enter");
      await checkMapCredits(dialog, ".maplibregl-ctrl-attrib", mapSources);
      assert.equal(await dialog.locator(".store-geo-pin.maplibregl-marker").count(), 1);
      await page.keyboard.press("Escape");
      await button("Открыть карту").and(stage.locator(":focus")).waitFor();
      await button("Открыть карту").press("Enter");
      assert(await canvas.evaluate((current, original) => current === original, originalCanvas));
      assert.equal(mapRequests, warmRequests);
      await dialog.getByRole("button", {name: "Закрыть"}).click();
      await button("Открыть карту").and(stage.locator(":focus")).waitFor();
      for (const key of ["staff", "services"]) {
        await stage.locator(".store-" + key + " .store-details").first().press("Enter");
        await stage.locator(".store-detail").waitFor();
        await layout();
        if (key === "services") {
          // Independent performer and service sequences can produce the same ID.
          await page.route("**/catalog?view=catalog*", async route => {
            const response = await route.fetch();
            const json = await response.json();
            json.data.performers[0].id = json.data.catalog.items[0].id;
            await route.fulfill({response, json});
          }, {times: 1});
        }
        await page.goBack();
        await stage.locator(".store-" + key + " article:first-child .store-details:focus").waitFor();
      }
    }
    if (path === "staff") {
      await button("Записаться · Анна").click();
      await button("Записаться · Pilates").waitFor();
      assert.equal(await stage.locator("[data-date]").count(), 0);
    }
    if (path === "master") {
      await button("Примеры работ 1 · Pilates").press("Enter");
      const viewer = stage.locator("dialog[open]");
      await viewer.getByText("Pilates", {exact: true}).waitFor();
      assert.match(await viewer.innerText(), /1\s?500\s*₽/);
      await viewer.getByRole("button", {name: "Записаться"}).press("Enter");
    } else await button("Записаться · Pilates").press("Enter");
    await stage.locator("[data-date]").first().waitFor();
    assert.equal(await stage.locator("[data-date]").count(), 7);
    await page.locator(".booking-utilities").getByRole("button", {name: "Назад"}).waitFor();
    assert.equal(await page.locator(".booking-brand:visible, [data-booking-location]:visible").count(), 0);
    await layout();
    if (path === "service") {
      const days = stage.locator("[data-date]");
      const first = await days.first().getAttribute("data-date");
      assert.deepEqual(await days.evaluateAll(rows => rows.map(row => row.dataset.date)),
        Array.from({length: 7}, (_, i) => new Date(Date.parse(first) + i * 86400000).toISOString().slice(0, 10)));
      await button("Следующие даты").click();
      await stage.locator(".visit-days button").first().waitFor();
      assert.equal(await days.first().getAttribute("data-date"),
        new Date(Date.parse(first) + 7 * 86400000).toISOString().slice(0, 10));
      await button("Предыдущие даты").click();
      assert.equal(await days.first().getAttribute("data-date"), first);
      await button("Анна").click();
      assert.equal(await button("Анна").getAttribute("aria-pressed"), "true");
      await button("Любой тренер").click();
      let release;
      const slow = new Promise(resolve => { release = resolve; });
      const endpoint = "**/availability?view=starts*";
      await page.route(endpoint, async route => {
        await slow;
        await route.fulfill({json: {data: {form_version: -1}}}).catch(error => {
          if (!error.message.includes("already handled")) throw error;
        });
      }, {times: 1});
      const sent = page.waitForRequest(endpoint);
      await days.nth(1).click();
      await sent;
      const skeleton = stage.locator(".work-skeleton-calendar");
      await skeleton.locator(".work-skeleton-shapes").waitFor();
      assert.equal(await skeleton.getAttribute("role"), "status");
      assert.equal(await skeleton.locator("[data-skeleton-label]").innerText(), "Загружаем расписание…");
      assert.equal(await skeleton.evaluate(el => el.getAnimations({subtree: true})
        .filter(animation => animation.animationName === "work-skeleton-pulse").length), 1);
      await page.route(endpoint, route => route.abort(), {times: 1});
      await days.nth(2).click();
      release();
      await button("Повторить").waitFor();
      assert.equal(await skeleton.count(), 0);
      await button("Повторить").click();
      await button("Найти ближайшее время").waitFor();
      assert.equal(await days.nth(2).getAttribute("aria-pressed"), "true");
    }
    await button("Найти ближайшее время").click();
    const times = stage.locator(".visit-times button");
    await times.first().waitFor();
    assert.match(await stage.locator(".visit-date").innerText(), /^Выберите время/);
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
      await button("Тренеры").click();
      await stage.locator(".store-staff .booking-primary:focus").waitFor();
      await button("Записаться · Ира").click();
      await stage.getByText("Занятия 1 · Ира").waitFor();
      assert.equal(await stage.locator("[data-date], [name=name]").count(), 0);
      await page.goBack();
      await button("Записаться · Анна").click();
      await button("Записаться · Pilates").click();
      await button("Найти ближайшее время").click();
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
      let key, releaseBooking;
      const held = new Promise(resolve => { releaseBooking = resolve; });
      await page.route("**/bookings", async route => {
        key = route.request().headers()["idempotency-key"];
        await held;
        const response = await route.fetch();
        assert(response.ok());
        await route.abort();
      }, {times: 1});
      const submit = button("Записаться");
      await submit.click();
      try {
        await page.waitForFunction(() => {
          const pending = document.querySelector("button.work-action-pending[aria-busy=true]:disabled");
          return pending && getComputedStyle(pending, "::after").visibility === "visible";
        });
        assert(await submit.isDisabled());
      } finally {
        releaseBooking();
      }
      await button("Повторить проверку записи").waitFor();
      assert.equal(await stage.locator(".work-action-pending").count(), 0);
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

    const version = await page.locator("#public-booking").evaluate(el => JSON.parse(el.dataset.config).version);
    await page.route("**/availability?view=starts*", async route => {
      await route.fulfill({json: {data: {form_version: version, starts: [], closed: true}}});
    });
    await page.clock.setFixedTime(new Date("2026-12-31T21:30:00+03:00"));
    await page.goto(url);
    await button("Записаться · Pilates").click();
    await stage.locator("[data-date]").first().waitFor();
    assert.equal(await stage.locator("[data-date]").last().getAttribute("data-date"), "2027-01-06");
    await stage.getByText("В этот день нет приёма").waitFor();
    assert.match(await stage.locator(".visit-month").innerText(), /декабрь — январь/i);
  }
  if (mode === "master") {
    await page.reload();
    await stage.locator(".store-info").waitFor();
    assert.equal(legacyMaps, 0);
    assert.equal(mapRequests, 0);
    assert.equal(await page.getByRole("button", {name: "Мои записи"}).count(), 0);
    assert.equal(await page.locator("[data-booking-language]").count(), 0);
    await page.goto(url + "&lang=en");
    await button("Записаться · Pilates").waitFor();
    assert.equal(await page.locator("html").getAttribute("lang"), "ru");
    assert.doesNotMatch((await Promise.all(responses)).join(""), /Secret-street|Hidden-door|55\.12345|37\.12345/);
  }
  if (mode === "pro") {
    await catalogPaths();
    await crowdedStore();
  }
  assert.deepEqual(errors, []);
} catch (error) {
  console.error(await page.locator("body").innerText().then(text => text.slice(-400)));
  throw error;
} finally { await browser.close(); }

async function checkLocationGallery() {
  const gallery = stage.getByRole("region", {name: "Фото локации", exact: true});
  const first = gallery.getByRole("button", {name: "Открыть фото локации 1 / 2", exact: true});
  const second = gallery.getByRole("button", {name: "Открыть фото локации 2 / 2", exact: true});
  const previous = gallery.getByRole("button", {name: "Фото локации · Назад", exact: true});
  const next = gallery.getByRole("button", {name: "Фото локации · Вперёд", exact: true});
  const firstPhoto = await first.locator("img").getAttribute("src");
  const [firstAsset, lastAsset] = await page.locator('img[data-location-photo="gallery"]').evaluateAll(images =>
    images.map(img => new URL(img.dataset.photoLarge, location.href).href));
  assert(photoRequests.some(url => photoRequest(url, 720) && url.searchParams.get("kind") === "branch"));
  assert(!photoRequests.some(url => photoRequest(url, 1920)));
  assert.equal(await first.locator("svg").count(), 0);
  assert.equal(await gallery.locator(".store-gallery-dots span").count(), 2);
  assert(await first.evaluate(button => {
    const box = button.getBoundingClientRect();
    const copy = button.closest(".store-hero").querySelector(".store-copy").getBoundingClientRect();
    return box.width === 360 && box.height === 360 && box.right < copy.left;
  }));
  assert.equal(await previous.count(), 0);
  await checkGalleryArrow(next, "right");
  await first.press("ArrowLeft");
  await first.waitFor();
  await next.press("Enter");
  await previous.and(gallery.locator(":focus-visible")).waitFor();
  assert.equal(await next.count(), 0);
  await checkGalleryArrow(previous, "left");
  await page.waitForFunction(src => {
    const current = document.querySelector(".store-gallery-open img").getAttribute("src");
    return current && current !== src;
  }, firstPhoto);
  await second.press("ArrowRight");
  await second.waitFor();
  await previous.press("Enter");
  await next.and(gallery.locator(":focus-visible")).waitFor();
  let releaseFirst;
  const held = new Promise(resolve => { releaseFirst = resolve; });
  await page.route(firstAsset, async route => {
    await held;
    await route.continue().catch(() => {});
  }, {times: 1});
  const firstRequest = page.waitForRequest(request => request.url() === firstAsset);
  await first.press("Enter");
  const viewer = stage.getByRole("dialog", {name: "Фото локации"}).and(stage.locator('[data-photo-index="0"]'));
  await viewer.waitFor();
  await firstRequest;
  assert.equal(await viewer.getByRole("heading").count(), 0);
  await viewer.locator(".store-viewer-preview").evaluate(img => img.decode());
  assert.equal(await viewer.locator(".store-viewer-large").count(), 0);
  assert(await viewer.evaluate(dialog =>
    dialog.clientWidth === document.documentElement.clientWidth && dialog.clientHeight === innerHeight));
  assert.match(await viewer.evaluate(dialog => getComputedStyle(dialog, "::backdrop").backgroundColor), /0\.85/);
  assert.equal(await viewer.getByRole("button", {name: "Назад", exact: true}).count(), 0);
  await checkGalleryArrow(viewer.getByRole("button", {name: "Вперёд", exact: true}));
  await page.keyboard.press("ArrowLeft");
  await viewer.waitFor();
  const lastRequest = page.waitForRequest(request => request.url() === lastAsset);
  await viewer.getByRole("button", {name: "Вперёд", exact: true}).press("Enter");
  const viewerLast = stage.getByRole("dialog", {name: "Фото локации"}).and(stage.locator('[data-photo-index="1"]'));
  const backInViewer = viewerLast.getByRole("button", {name: "Назад", exact: true});
  await backInViewer.and(viewerLast.locator(":focus-visible")).waitFor();
  await lastRequest;
  await viewerLast.locator(".store-viewer-large").waitFor();
  releaseFirst();
  assert.deepEqual(photoRequests.filter(url => photoRequest(url, 1920)).map(url => url.href), [firstAsset, lastAsset]);
  assert.equal(await viewerLast.getByRole("button", {name: "Вперёд", exact: true}).count(), 0);
  await checkGalleryArrow(backInViewer);
  assert.equal(await backInViewer.evaluate(el => getComputedStyle(el, "::before").outlineColor), "rgb(255, 255, 255)");
  await page.keyboard.press("ArrowRight");
  await viewerLast.waitFor();
  await page.keyboard.press("Escape");
  await first.and(stage.locator(":focus-visible")).waitFor();
  await page.route(firstAsset, route => route.abort(), {times: 1});
  const failed = page.waitForEvent("requestfailed", {predicate: request => request.url() === firstAsset});
  await first.click();
  await viewer.waitFor();
  await viewer.locator(".store-viewer-preview").evaluate(img => img.decode());
  await failed;
  assert.equal(await viewer.locator(".store-viewer-large").count(), 0);
  const media = await viewer.locator(".store-viewer-media").boundingBox();
  await page.mouse.click(media.x + media.width / 2, media.y + media.height / 2);
  await viewer.waitFor();
  await page.mouse.click(media.x + 4, media.y + media.height / 2);
  await viewer.waitFor({state: "hidden"});
  await first.and(stage.locator(":focus")).waitFor();

  const mobile = await browser.newPage({hasTouch: true, isMobile: true, viewport: {width: 390, height: 844}});
  try {
    await mobile.goto(url + "&lang=ru");
    const open = mobile.getByRole("button", {name: "Открыть фото локации 1 / 2", exact: true});
    const last = mobile.getByRole("button", {name: "Открыть фото локации 2 / 2", exact: true});
    const bounds = await open.boundingBox();
    assert(bounds && bounds.width === bounds.height && bounds.width < 390);
    await checkGalleryArrow(mobile.getByRole("button", {name: "Фото локации · Вперёд", exact: true}), "right");
    const cdp = await mobile.context().newCDPSession(mobile);
    const swipe = async (area, delta) => {
      const {x: left, y: top, width, height} = await area.boundingBox();
      const x = Math.round(left + width / 2);
      const y = Math.round(top + height / 2);
      await cdp.send("Input.dispatchTouchEvent", {type: "touchStart", touchPoints: [{x, y}]});
      for (let step = 1; step <= 5; step++) {
        await pause(22);
        await cdp.send("Input.dispatchTouchEvent", {
          type: "touchMove", touchPoints: [{x: x + Math.round(delta * step / 5), y}]
        });
      }
      await cdp.send("Input.dispatchTouchEvent", {type: "touchEnd", touchPoints: []});
    };
    await open.tap();
    const fullFirst = mobile.getByRole("dialog", {name: "Фото локации"}).and(mobile.locator('[data-photo-index="0"]'));
    const fullLast = mobile.getByRole("dialog", {name: "Фото локации"}).and(mobile.locator('[data-photo-index="1"]'));
    await fullFirst.waitFor();
    await swipe(fullFirst.locator(".store-frame"), 90);
    await fullFirst.waitFor();
    await swipe(fullFirst.locator(".store-frame"), -90);
    await fullLast.waitFor();
    await swipe(fullLast.locator(".store-frame"), -90);
    await fullLast.waitFor();
    await checkGalleryArrow(fullLast.getByRole("button", {name: "Назад", exact: true}));
    await swipe(fullLast.locator(".store-frame"), 90);
    await fullFirst.getByRole("button", {name: "Закрыть", exact: true}).press("Enter");
    await open.waitFor();
    await swipe(open, 90);
    await open.waitFor();
    await swipe(open, -90);
    await last.waitFor();
    await checkGalleryArrow(mobile.getByRole("button", {name: "Фото локации · Назад", exact: true}), "left");
    await swipe(last, -90);
    await last.waitFor();
    assert.equal(await mobile.locator("dialog[open]").count(), 0);
    // Pause between gestures as when looking at the selected photo before opening it.
    await pause(400);
    await last.tap({position: {x: Math.round(bounds.width / 2 + 50), y: Math.round(bounds.height / 2 + 50)}});
    await fullLast.waitFor();
    const mobileImage = fullLast.locator(".store-viewer-preview");
    await mobileImage.evaluate(img => img.decode());
    const area = await mobileImage.boundingBox();
    await mobile.mouse.click(area.x + area.width / 2, area.y + 4);
    await fullLast.waitFor({state: "hidden"});
  } finally { await mobile.close(); }
}

async function checkServiceGallery() {
  const serviceDetails = stage.locator(".store-services .store-details").filter({hasText: "Pilates"});
  await serviceDetails.scrollIntoViewIfNeeded();
  await serviceDetails.locator("img[src]").waitFor();
  const serviceThumb = photoRequests.find(url => photoRequest(url, 320) && url.searchParams.get("kind") === "service");
  assert(serviceThumb);
  assert.equal(photoRequests.filter(url => url.href === serviceThumb.href).length, 1);
  assert(!photoRequests.some(url => photoRequest(url, 1920)));
  const response = page.waitForResponse(item => item.ok() && new URL(item.url()).searchParams.get("view") === "service");
  await serviceDetails.press("Enter");
  const {data} = await (await response).json();
  const photo = data.service.gallery[0];
  for (const [field, size] of [["thumb", 320], ["data", 720], ["large", 1920]]) {
    assert(photoRequest(new URL(photo[field], page.url()), size));
  }
  const button = stage.locator(".detail-photos button").first();
  await button.locator("img[src]").evaluate(img => img.decode());
  const full = page.waitForRequest(request => request.url() === new URL(photo.large, page.url()).href);
  await button.press("Enter");
  await full;
  const dialog = stage.getByRole("dialog", {name: "Pilates", exact: true});
  await dialog.locator(".store-viewer-large").waitFor();
  await page.keyboard.press("Escape");
  await button.and(stage.locator(":focus")).waitFor();
  await page.goBack();
  await serviceDetails.and(stage.locator(":focus")).waitFor();
}

async function checkGalleryArrow(arrow, edge = null) {
  const dimensions = await arrow.evaluate((button, edge) => {
    const box = button.getBoundingClientRect();
    const circle = getComputedStyle(button, "::before");
    const photo = button.closest(".store-gallery-frame")?.querySelector("img").getBoundingClientRect();
    return {
      hitsize: [box.width, box.height],
      circle: [circle.width, circle.height],
      fits: box.left >= 0 && box.right <= innerWidth,
      centeredX: !edge || Math.abs(box.left + box.width / 2 - photo[edge]) < 1,
      centeredY: !edge || Math.abs(box.top + box.height / 2 - (photo.top + photo.height / 2)) < 1
    };
  }, edge);
  assert.deepEqual(dimensions, {hitsize: [44, 44], circle: ["36px", "36px"], fits: true, centeredX: true, centeredY: true});
}

async function crowdedStore() {
  const img = "/work-assets/brand/ritmica-icon.svg";
  const landmark = "Аптека рядом со входом";
  let locationDetails = {landmarks: landmark, directions: "Вход со двора", map_preview_url: img};
  let showYandex = true;
  await page.route("**/catalog?view=catalog*", async route => {
    const response = await route.fetch();
    const json = await response.json();
    const data = json.data;
    const repeat = (item, count) => Array.from({length: count}, (_, i) =>
      ({...item, id: i + 1, name: i ? "Карточка " + i : "Оченьдлинноеназвание".repeat(4)}));
    data.branch.description = "Описание ".repeat(120);
    Object.assign(data.branch, locationDetails);
    if (!showYandex) {
      data.branch.map_url = null;
      if (data.card?.links) delete data.card.links.yandex;
    }
    data.performers = repeat(data.performers[0], 4);
    data.performers[0].public_description = data.branch.description;
    data.performers[1].bookable = false;
    data.catalog.items = repeat({...data.catalog.items[0], gallery: [{data: img}]}, 12);
    data.catalog.total = 19;
    data.works = repeat({thumb: img, data: img}, 7);
    await route.fulfill({response, json});
  });
  await page.route("**/catalog?view=gallery*", async route => {
    const response = await route.fetch();
    const json = await response.json();
    json.data.works = Array.from({length: 7}, (_, i) => ({id: i + 1, data: img}));
    await route.fulfill({response, json});
  });
  let releaseMap;
  mapResponse = new Promise(resolve => { releaseMap = resolve; });
  await page.goto(url + "&wide=1");
  await stage.locator(".store-gallery-open img").waitFor();
  const mapPreview = button("Карта расположения");
  const address = stage.getByRole("region", {name: "Адрес", exact: true});
  const openMap = address.getByRole("button", {name: "Открыть карту", exact: true});
  const directions = address.locator("summary.work-disclosure-trigger");
  await directions.waitFor();
  assert.equal(await address.getByText(landmark).count(), 0);
  await address.getByText("Вход со двора", {exact: true}).waitFor({state: "hidden"});
  async function waitForCenteredPin() {
    await page.waitForFunction(section => {
      const preview = section.querySelector(".store-map-preview");
      const {top} = preview.getBoundingClientRect();
      const actionTop = section.querySelector(".store-address-actions").firstElementChild.getBoundingClientRect().top;
      const pin = preview.querySelector(".store-geo-pin svg").getBoundingClientRect();
      const photo = preview.querySelector("img").getBoundingClientRect();
      return Math.abs(pin.top + pin.bottom - top - actionTop) < 2 &&
        Math.abs(pin.bottom - photo.top - photo.height / 2) < 1;
    }, await address.elementHandle());
  }
  await mapPreview.locator("img").evaluate(img => img.decode());
  assert.equal(await mapPreview.locator(".store-geo-pin").count(), 1);
  assert.equal(await address.getByRole("button", {name: "Скопировать адрес"}).count(), 0);
  assert.equal(await address.locator(".store-address-map .store-map-credits").count(), 0);
  assert.equal(await mapPreview.locator("button, a").count(), 0);
  assert.equal(await stage.locator("iframe").count(), 0);
  await mapPreview.press("Enter");
  const dialog = stage.getByRole("dialog", {name: "Место приёма"});
  await dialog.locator(".store-map-snapshot img").waitFor();
  releaseMap(false);
  await dialog.getByText("Карта недоступна", {exact: true}).waitFor({timeout: 10000});
  mapResponse = null;
  await dialog.locator(".store-map-snapshot img").waitFor();
  assert.equal(legacyMaps, 0);
  await checkMapCredits(dialog, ".store-map-credits", mapSources.slice(1));
  await dialog.getByRole("button", {name: "Закрыть"}).click();
  await mapPreview.and(stage.locator(":focus")).waitFor();
  await openMap.click();
  await dialog.waitFor();
  await page.keyboard.press("Escape");
  await openMap.and(stage.locator(":focus")).waitFor();
  await button("Развернуть").click();
  await button("Свернуть").click();
  await page.setViewportSize({width: 1440, height: 844});
  const title = address.getByRole("heading", {name: "Secret-street", exact: true});
  const titlePosition = el => {
    const {top, left, width} = el.getBoundingClientRect();
    return [top + scrollY, left, width];
  };
  const collapsedTitle = await title.evaluate(titlePosition);
  await directions.getByText("Как пройти", {exact: true}).waitFor();
  const routePhoto = address.locator(".store-route-photos img").first();
  await routePhoto.waitFor({state: "hidden"});
  await directions.press("Enter");
  assert(await directions.evaluate(summary => summary.matches(":focus-visible")));
  await stage.getByText("Вход со двора").waitFor();
  await routePhoto.waitFor();
  await routePhoto.evaluate(img => img.decode());
  assert.equal(await title.evaluate(h => getComputedStyle(h.parentElement, "::after").content), "none");
  const expandedTitle = await title.evaluate(titlePosition);
  assert.deepEqual(expandedTitle.slice(1), collapsedTitle.slice(1));
  assert(expandedTitle[0] <= collapsedTitle[0]);
  assert(await directions.evaluate(summary => {
    const content = summary.closest("details").nextElementSibling;
    return content.getBoundingClientRect().top >= summary.getBoundingClientRect().bottom;
  }));
  await directions.press("Space");
  await stage.getByText("Вход со двора").waitFor({state: "hidden"});
  await routePhoto.waitFor({state: "hidden"});
  await stage.getByText("Запись недоступна").waitFor();
  assert.deepEqual(await stage.locator("h3").allTextContents(), ["Secret-street", "Тренеры 4", "Занятия 19", "Примеры работ 7"]);
  await openMap.hover();
  assert(await openMap.evaluate(button =>
    getComputedStyle(button).backgroundColor === "rgb(247, 246, 245)"));
  await page.mouse.move(0, 0);
  for (const [width, scale, singleRow] of [[1440, 100, true], [768, 125, false], [440, 100, true],
    [390, 100, false], [320, 125, false]]) {
    await page.setViewportSize({width, height: 844});
    await page.evaluate(scale => document.documentElement.style.fontSize = scale + "%", scale);
    await waitForCenteredPin();

    assert(await address.evaluate((section, {width, singleRow}) => {
      const bounds = section.getBoundingClientRect();
      const title = section.querySelector("h3").getBoundingClientRect();
      const trigger = section.querySelector("summary");
      const directions = trigger.getBoundingClientRect();
      const preview = section.querySelector(".store-map-preview");
      const map = preview.getBoundingClientRect();
      const photo = preview.querySelector("img");
      const actions = section.querySelector(".store-address-actions");
      const [open, yandex] = actions.children;
      const first = open.getBoundingClientRect();
      const second = yandex.getBoundingClientRect();
      if (getComputedStyle(photo).objectFit !== "cover" || getComputedStyle(section).borderTopWidth !== "1px" ||
          getComputedStyle(section).borderTopLeftRadius !== "22px" ||
          getComputedStyle(preview).borderTopLeftRadius !== "14px") return false;
      for (const control of [open, yandex]) {
        const style = getComputedStyle(control);
        if (style.backgroundColor !== "rgb(255, 255, 255)" || style.borderTopWidth !== "1px" ||
            style.borderTopLeftRadius !== "8px" || style.boxShadow === "none" || control.scrollWidth > control.clientWidth) return false;
        const label = document.createRange();
        label.selectNodeContents(control.lastElementChild);
        if (label.getClientRects().length !== 1) return false;
      }
      if (first.height < 44 || second.height < 44 || Math.abs(first.width - second.width) > 1 ||
          Math.abs(first.left - map.left - 10) > 1 || Math.abs(map.right - second.right - 10) > 1 ||
          first.top <= map.top || Math.abs(map.bottom - second.bottom - 10) > 1) return false;
      if (singleRow ? first.top !== second.top || Math.abs(second.left - first.right - 8) > 1
        : Math.abs(second.top - first.bottom - 8) > 1 || first.left !== second.left) return false;
      if ((width >= 768 && title.bottom > directions.top) || directions.left !== title.left ||
          getComputedStyle(trigger).backgroundColor === "rgba(0, 0, 0, 0)") return false;
      if (Math.abs(map.right - bounds.right + 13) > 1 || map.height < 192 || map.height > 200) return false;
      const skyline = getComputedStyle(section.querySelector(".store-heading"), "::after");
      if (width < 768) {
        const label = trigger.querySelector("[data-contact-title]");
        const arrow = trigger.querySelector("svg").getBoundingClientRect();
        if (width === 440 && getComputedStyle(label).clipPath !== "none") return false;
        if (directions.height < 44 || title.top < directions.top || title.bottom > directions.bottom ||
            title.right > arrow.left || !trigger.contains(section.querySelector("h3"))) return false;
        return skyline.content === "none" && title.top > map.bottom && Math.abs(map.left - bounds.left - 13) < 1;
      }
      return directions.right < map.left && Math.abs(map.width - Math.min(400, (bounds.width - 26) * .56)) < 1 &&
        Math.abs(title.top - map.top - 16) < 1 && skyline.maskImage.includes("address-skyline.svg") &&
        parseFloat(skyline.height) > 0 && parseFloat(skyline.height) <= 72 &&
        directions.bottom <= bounds.bottom - parseFloat(skyline.height);
    }, {width, singleRow}), "address layout at " + width + "px and " + scale + "% text");
    if (width === 1440 || width === 440) {
      await directions.press("Tab");
      await mapPreview.and(stage.locator(":focus")).waitFor();
      await page.keyboard.press("Tab");
      await openMap.and(stage.locator(":focus-visible")).waitFor();
      await page.keyboard.press("Tab");
      await address.getByRole("link", {name: "Открыть в Яндекс", exact: true})
        .and(stage.locator(":focus-visible")).waitFor();
    }
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    assert(await stage.locator(".store-gallery-open img").evaluate(photo =>
      photo.offsetWidth === photo.offsetHeight && getComputedStyle(photo).objectFit === "cover"));
    assert(await stage.locator(".store-work img").evaluateAll(images => images.every(image =>
      image.offsetWidth > 0 && image.offsetWidth === image.offsetHeight && getComputedStyle(image).objectFit === "cover")));
    assert(await stage.locator(".store-heading [data-all]").evaluateAll(links =>
      links.every(link => getComputedStyle(link).textDecorationLine === "none")));
    assert(await stage.locator(".store-staff .booking-primary").first().evaluate(button =>
      button.offsetHeight >= 44 && button.offsetWidth >= button.parentElement.clientWidth - 24));
    assert.equal(await stage.locator(".store-services article:visible").count(), width >= 768 ? 3 : 12);
    assert(await stage.locator(".store-card:visible").evaluateAll(cards =>
      cards.every(card => card.scrollWidth <= card.clientWidth + 1)));
    if (width >= 768) {
      const next = button("Примеры работ · Вперёд");
      await next.hover();
      assert(await next.evaluate(button =>
        getComputedStyle(button).borderWidth === "0px" && getComputedStyle(button).boxShadow === "none"));
      if (await next.isEnabled()) await next.press("Enter");
      await page.waitForFunction(() => document.querySelector(".store-works").scrollLeft > 0);
      await button("Тренеры · Вперёд").waitFor({state: width === 768 ? "visible" : "hidden"});
    } else assert.equal(await stage.locator(".store-arrows:visible").count(), 0);
    for (const track of await stage.locator(".store-track").all()) {
      const last = track.locator(".store-details:visible").last();
      await last.focus();
      await page.waitForFunction(el => {
        const rect = el.getBoundingClientRect();
        const area = el.closest(".store-track").getBoundingClientRect();
        return rect.right <= area.right + 1 && rect.left >= area.left - 1;
      }, await last.elementHandle());
    }
  }
  await page.evaluate(() => document.documentElement.style.fontSize = "200%");
  await waitForCenteredPin();
  assert(await address.locator(".store-map-action").evaluateAll(controls =>
    controls.every(control => control.scrollWidth <= control.clientWidth)));
  await page.evaluate(() => document.documentElement.style.fontSize = "125%");
  await button("Примеры работ 7").press("Enter");
  await stage.locator("dialog[open]").waitFor();
  await page.keyboard.press("ArrowLeft");
  await stage.locator('dialog[open][data-photo-index="5"]').waitFor();
  await page.keyboard.press("Escape");
  await stage.locator(".store-works button:focus").waitFor();
  const first = stage.locator(".store-services article").first();
  await first.locator(".store-details").focus();
  await first.scrollIntoViewIfNeeded();
  const {x, y, width} = await first.boundingBox();
  const cdp = await page.context().newCDPSession(page);
  for (const [type, fraction] of [["touchStart", .9], ["touchMove", .55], ["touchMove", .1], ["touchEnd", 0]]) {
    await cdp.send("Input.dispatchTouchEvent", {type, touchPoints: fraction ? [{x: x + fraction * width, y: y + 40}] : []});
  }
  await page.waitForFunction(() => {
    const track = document.querySelector(".store-services");
    return Math.abs(track.scrollLeft - track.firstChild.offsetWidth - 16) < 2;
  });
  await mapPreview.focus();
  await mapPreview.locator("img").dispatchEvent("error");
  await mapPreview.waitFor({state: "hidden"});
  await openMap.and(stage.locator(":focus")).waitFor();
  assert(await address.evaluate(section => {
    const heading = section.querySelector(".store-heading");
    const actions = section.querySelector(".store-address-actions");
    return actions.getBoundingClientRect().top >= heading.getBoundingClientRect().bottom;
  }));
  showYandex = false;
  for (const [hint, expected] of [[null, landmark], [" " + landmark + " ", landmark]]) {
    locationDetails = {landmarks: landmark, directions: hint, map_preview_url: img};
    await page.goto(url + "&wide=1");
    await directions.waitFor();
    const instructions = address.getByText(expected, {exact: true});
    await instructions.waitFor({state: "hidden"});
    await directions.press("Enter");
    await instructions.waitFor();
    assert.equal(await instructions.count(), 1);
    assert.equal(await address.locator(".store-address-actions").getByRole("button").count(), 1);
    assert.equal(await address.locator(".store-address-actions").getByRole("link").count(), 0);
    for (const width of [1440, 390]) {
      await page.setViewportSize({width, height: 844});
      await waitForCenteredPin();
    }
  }
  await page.setViewportSize({width: 320, height: 844});
  const longAddress = "Лесная улица, дом 8/12, корпус 2, помещение 103";
  locationDetails = {address: longAddress, directions: "Вход справа", map_preview_url: img};
  await page.goto(url + "&wide=1");
  const longTitle = directions.getByText(longAddress, {exact: true});
  await longTitle.waitFor();
  assert(await directions.evaluate(trigger => {
    const label = trigger.querySelector("[data-contact-title]");
    return getComputedStyle(label).clipPath !== "none" && trigger.scrollWidth <= trigger.clientWidth;
  }));
  await longTitle.click();
  await address.getByText("Вход справа").waitFor();
  await directions.press("Space");
  await address.getByText("Вход справа").waitFor({state: "hidden"});
  await page.setViewportSize({width: 390, height: 844});
  locationDetails = {landmarks: " ", directions: "Только маршрут", map_preview_url: null};
  await page.goto(url + "&wide=1");
  await title.waitFor();
  await directions.press("Enter");
  await address.getByText("Только маршрут", {exact: true}).waitFor();
  assert.equal(await mapPreview.count(), 0);
  await openMap.waitFor();
  locationDetails = {landmarks: null, directions: " ", map_preview_url: null};
  await page.goto(url + "&wide=1");
  await title.waitFor();
  await directions.press("Enter");
  await routePhoto.waitFor();
  assert.equal(await address.locator("[data-contact-methods] .booking-muted").count(), 0);
  await page.route(url + "&wide=1", async route => {
    const response = await route.fetch();
    const body = (await response.text()).replaceAll(' data-location-photo="directions"', "");
    await route.fulfill({response, body});
  }, {times: 1});
  await page.goto(url + "&wide=1");
  await title.waitFor();
  assert.equal(await directions.count(), 0);
  await openMap.waitFor();
}

async function catalogPaths() {
  await page.goto(url);
  await stage.locator("[data-all=services]").click();
  await stage.getByText("Занятия 69").waitFor();
  await page.route("**/catalog?view=catalog*", route => route.abort(), {times: 1});
  await button("Показать ещё · 57").click();
  await button("Повторить").click();
  await button("Показать ещё · 45").waitFor();
  const search = stage.locator(".catalog-filters input[type=search]");
  const select = stage.getByRole("combobox");
  await select.press("Enter");
  await page.keyboard.press("Escape");
  assert(await select.evaluate(el => el === document.activeElement));
  await select.press("Enter");
  await stage.getByRole("option", {name: "Без категории"}).click();
  await search.fill("SERVICE");
  await stage.getByText("Ничего не найдено").waitFor();
  await layout();
  await button("Сбросить фильтры").click();
  await button("Показать ещё · 57").waitFor();
  await select.press("ArrowDown");
  await stage.getByRole("option", {name: "Без категории"}).click();
  await search.fill("УСЛУГА");
  for (const left of [38, 26, 14, 2]) await button("Показать ещё · " + left).click();
  const cards = stage.locator(".catalog-list .store-details");
  await cards.nth(49).waitFor();
  assert.equal(new Set(await cards.evaluateAll(rows => rows.map(row => row.dataset.item))).size, 50);
  await layout();
  await cards.last().press("Enter");
  await stage.locator(".store-detail").waitFor();
  await page.goBack();
  await cards.nth(49).waitFor();
  assert(await cards.last().evaluate(el => el === document.activeElement));
  assert.equal(await search.inputValue(), "УСЛУГА");
  await page.goto(url);
  await stage.locator(".store-services .store-details").filter({hasText: "Pilates"}).click();
  await stage.locator(".detail-staff .store-details").filter({hasText: "Анна"}).click();
  await stage.locator(".store-detail").waitFor();
  const profile = page.url();
  assert.match(profile, /view=profile/);
  await page.reload();
  await stage.locator("[data-all=works]").click();
  await stage.locator(".store-grid button").last().click();
  await stage.locator("dialog[open]").waitFor();
  await page.keyboard.press("ArrowLeft");
  await stage.locator('dialog[open][data-photo-index="0"]').waitFor();
  await page.keyboard.press("Escape");
  await layout();
  await page.goBack();
  await stage.locator("[data-all=works]:focus").waitFor();
  const profileUrl = page.url();
  let releaseGallery;
  const waiting = new Promise(resolve => { releaseGallery = resolve; });
  await page.route("**/catalog?view=gallery*", async route => {
    await waiting;
    await route.fulfill({status: 404, json: {error: "not_found"}});
  }, {times: 1});
  const lateResponse = page.waitForResponse(item => item.status() === 404 && item.url().includes("view=gallery"));
  const work = stage.locator(".store-works button").first();
  await work.press("Enter");
  await stage.locator(".store-viewer[open]").waitFor();
  await page.keyboard.press("Escape");
  await work.and(stage.locator(":focus")).waitFor();
  releaseGallery();
  await lateResponse;
  await stage.locator(".store-works button[aria-busy]").waitFor({state: "detached"});
  assert.equal(page.url(), profileUrl);
  assert.equal(await stage.locator("dialog[open]").count(), 0);

  await page.route("**/catalog?view=gallery*", async route => {
    const response = await route.fetch();
    const json = await response.json();
    json.data.works = [];
    await route.fulfill({response, json});
  }, {times: 1});
  await stage.locator(".store-works button").first().click();
  await stage.locator(".store-works button[aria-busy]").waitFor({state: "detached"});
  await stage.locator(".store-detail").waitFor();
  assert.equal(await stage.locator("dialog[open]").count(), 0);
  await page.goBack();
  await stage.locator(".detail-staff").waitFor();
  assert.equal(await stage.locator(".detail-staff article").count(), 1);
  await button("Записаться · Анна").click();
  await stage.locator("[data-date]").first().waitFor();
  assert.equal(await button("Любой тренер").count(), 0);
  const changed = new URL(profile);
  changed.searchParams.set("terms", "old");
  await page.goto(changed.href);
  await button("Подтвердить условия").click();
  await stage.locator(".store-detail .booking-primary").click();
  await stage.locator("[data-date]").first().waitFor();
  for (const key of ["service_id", "performer_id", "branch_id"]) {
    const revoked = new URL(profile);
    revoked.searchParams.set(key, "999999999");
    await page.goto(revoked.href);
    await page.getByText(key === "branch_id" ? /по этой ссылке недоступны/ : "Запись недоступна").waitFor();
    assert.equal(await stage.locator("[data-date], .store-detail").count(), 0);
  }
  await page.goto(url + "&view=gallery");
  await stage.getByText("Запись недоступна").waitFor();
}
