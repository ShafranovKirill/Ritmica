import assert from "node:assert/strict";
import { chromium } from "playwright-core";

const browser = await chromium.launch({ channel: "chrome" });
try {
  const url = "http://localhost:4000";
  const page = await browser.newPage({ baseURL: url });
  const errors = [];
  page.on("pageerror", e => errors.push(e.message));
  page.setDefaultTimeout(5000);
  await page.context().addCookies([{ url, name: "_ritmica_work", value: process.env.COOKIE }]);
  const toggle = page.locator("[data-journal-rail]");
  const picker = page.locator("#page-route-trigger");
  const menu = page.locator("#page-route-menu");
  const tabs = page.locator("header .header-tabs:visible");
  async function checkHeader() {
    const geometry = await toggle.evaluate(button => {
      const header = button.closest("header");
      const style = getComputedStyle(header);
      const bounds = header.getBoundingClientRect();
      const center = bounds.top + (bounds.height - parseFloat(style.borderBottomWidth)) / 2;
      const controls = [button, ...header.querySelectorAll(".work-page-title h1:not(.work-sr-only), .admin-actions .work-button")];
      return {
        padding: [style.paddingTop, style.paddingBottom],
        contentHeight: bounds.height - parseFloat(style.borderBottomWidth) - parseFloat(style.paddingTop) - parseFloat(style.paddingBottom),
        offsets: controls.filter(el => el.getClientRects().length).map(el => {
          const rect = el.getBoundingClientRect();
          return rect.top + rect.height / 2 - center;
        })
      };
    });
    assert.deepEqual(geometry.padding, ["16px", "16px"], page.url());
    if (page.viewportSize().width === 1440 || geometry.contentHeight <= 44)
      assert(geometry.offsets.every(offset => Math.abs(offset) < 1), page.url() + JSON.stringify(geometry));
  }
  async function checkNav(count) {
    if (!count) await checkHeader();
    assert.equal(await tabs.count(), count, page.url());
    const titles = page.locator("header :is(h1, #page-route-trigger, .operator-organization-picker .work-filter-select-trigger):visible");
    for (const title of await titles.all()) {
      assert.deepEqual(await title.evaluate(el => [getComputedStyle(el).fontSize, getComputedStyle(el).fontWeight]), ["18px", "500"], page.url());
    }
    const sizes = await page.locator("header :is(.header-tabs a, .admin-actions .work-button, .work-back-link):visible")
      .evaluateAll(items => items.filter(el => el.innerText.trim()).map(el => [el.innerText, getComputedStyle(el).fontSize]));
    assert.deepEqual(sizes.filter(([, size]) => size !== "14px"), [], page.url());
    if (count) {
      assert.deepEqual(await tabs.locator("a").evaluateAll(links => links.filter(link => {
        const icon = link.querySelector("svg[aria-hidden=true]");
        return !icon || icon.getBoundingClientRect().width !== 16 || !icon.getBBox().width;
      }).map(link => link.innerText)), [], page.url());
      const offset = await tabs.locator("a[aria-current]").evaluate(link => {
        const style = getComputedStyle(link);
        if (style.fontWeight !== "500" || style.color !== getComputedStyle(link.querySelector("svg")).color)
          throw new Error("Active tab and icon should share the same tone");
        const header = link.closest("header");
        const line = getComputedStyle(link, "::after");
        if (line.height !== "2px") throw new Error("Unexpected active tab thickness: " + line.height);
        const rect = link.getBoundingClientRect();
        if (rect.height !== 32 || line.transform !== "none") throw new Error("Unexpected tab height or indicator transform");
        return rect.bottom - parseFloat(line.bottom) - header.getBoundingClientRect().bottom;
      });
      assert(Math.abs(offset) < 0.1, page.url() + " indicator offset " + offset);
    }
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  }
  for (const width of [1440, 390]) {
    const wide = width === 1440;
    await page.setViewportSize({ width, height: 900 });
    await page.goto(process.env.CATEGORIES);
    await page.locator(".phx-connected").first().waitFor();
    await checkNav(wide ? 0 : 1);
    await toggle.click();
    if (!wide) {
      await page.locator(".work-shell.sidebar-expanded").waitFor();
      assert.equal(await tabs.count(), 0);
      await checkHeader();
      await page.locator("[data-sidebar-toggle]").click();
    }
    await checkNav(1);
    assert.equal(await tabs.locator("[aria-current]").innerText(), "Категории");
    await tabs.getByText("Услуги", {exact:true}).click();
    await page.locator("#branch-service-tabs [aria-current]", {hasText:"Услуги"}).waitFor();
    if (wide) await toggle.click();
    await page.goto(process.env.COMPANY);
    await page.locator("#analytics-tabs").waitFor();
    await page.locator(".phx-connected").first().waitFor();
    await checkNav(1);
    assert.equal(await toggle.evaluate(el => getComputedStyle(el.closest("header")).paddingTop), "16px");
    assert.equal(Math.round((await toggle.boundingBox()).y), 16);
    const rail = page.locator("ritmica-rail-toggle");
    assert.equal(await rail.evaluate(el => getComputedStyle(el, "::after").content), "none");
    const button = await toggle.boundingBox();
    const heading = await page.locator(".work-page-title h1").boundingBox();
    assert.equal(heading.x - button.x - button.width, 16);
    const firstTab = await tabs.locator("a").first().boundingBox();
    assert.equal(Math.round(firstTab.y - button.y - button.height), 12);
    for (const theme of ["light", "dark"]) {
      await page.evaluate(theme => document.documentElement.dataset.theme = theme, theme);
      await page.waitForFunction(() => {
        const heading = document.querySelector(".work-page-title h1");
        const trigger = document.querySelector("#page-route-trigger");
        const active = document.querySelector("#analytics-tabs [aria-current]");
        const tone = getComputedStyle(active).color;
        return getComputedStyle(heading).color === tone && getComputedStyle(trigger).color === tone
          && getComputedStyle(active.querySelector("svg")).color === tone;
      });
    }
    await page.evaluate(() => document.documentElement.dataset.theme = "light");
    assert.equal(await picker.isVisible(), !wide);
    if (wide) await toggle.click();
    await checkNav(1);
    assert.equal(await picker.innerText(), "Сводная аналитика");
    assert.equal(await tabs.locator("a").count(), 3);
    const background = await picker.evaluate(el => getComputedStyle(el).backgroundColor);
    await picker.hover();
    assert.equal(await picker.evaluate(el => getComputedStyle(el).textDecorationLine), "none");
    await page.waitForFunction(before => getComputedStyle(document.getElementById("page-route-trigger")).backgroundColor !== before, background);
    await picker.focus();
    await page.keyboard.press("Enter");
    await menu.locator("a[aria-current]:focus-visible").waitFor();
    assert.equal(await menu.locator("a svg[aria-hidden=true]:visible").count(), 3);
    assert.deepEqual(await menu.locator("a").allInnerTexts(), ["Сводная аналитика", "Клиенты", "Реестр записей"]);
    await page.keyboard.press("Escape");
    await page.locator("#page-route-trigger:focus-visible").waitFor();
    await tabs.getByText("Сотрудники").click();
    await page.locator("#analytics-tabs [aria-current]", {hasText:"Сотрудники"}).waitFor();
    await checkNav(1);
    await picker.click();
    const clients = menu.getByText("Клиенты");
    await clients.hover();
    assert.equal(await clients.evaluate(el => getComputedStyle(el).textDecorationLine), "none");
    await clients.click();
    await page.locator("header .page-routes [aria-current]", {hasText:"Клиенты"}).waitFor();
    await checkNav(1);
    if (wide) {
      await toggle.click();
      await checkNav(0);
    }
  }
  // Check every multi-page group available to the fixture, using the sidebar as the reference.
  await page.setViewportSize({ width: 1440, height: 900 });
  const targets = await page.locator("#work-sidebar-nav .work-nav-children").evaluateAll(groups =>
    groups.flatMap(group => group.children.length > 1 ? Array.from(group.querySelectorAll("a"), a => a.href) : [])
  );
  assert(targets.length >= 5);
  for (const target of targets) {
    await page.goto(target);
    await page.locator(".phx-connected").first().waitFor();
    const active = page.locator("#work-sidebar-nav .work-nav-group.is-active .work-nav-children a");
    const links = list => list.evaluateAll(items => items.map(a => [a.textContent.trim(), a.href, a.ariaCurrent]));
    const expected = await links(active);
    assert(expected.length > 1, target);
    assert.equal(await page.locator(".page-routes:visible, #page-route-trigger:visible").count(), 0, target);
    if (!await tabs.count()) await checkHeader();
    await toggle.click();
    await checkNav(1);
    assert.deepEqual(await links(page.locator("header :is(.page-routes, #page-route-menu) a")), expected, target);
    await toggle.click();
    await page.setViewportSize({ width: 390, height: 900 });
    await checkNav(1);
    await page.setViewportSize({ width: 1440, height: 900 });
  }
  await page.context().addCookies([{ url, name: "_ritmica_work", value: process.env.ADMIN_COOKIE }]);
  for (const width of [1440, 390]) {
    await page.setViewportSize({ width, height: 900 });
    for (const path of ["/admin", "/admin/counterparties", "/admin/integrations", process.env.ADMIN_COMPANY]) {
      await page.goto(path);
      await page.locator("#operator-screen [data-journal-rail]").waitFor();
      await page.locator(".phx-connected").first().waitFor();
      await checkNav(path === process.env.ADMIN_COMPANY ? 1 : 0);
      assert.equal(await picker.count(), 0);
    }
  }
  assert.deepEqual(errors, []);
} finally {
  await browser.close();
}
