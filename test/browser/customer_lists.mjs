import assert from "node:assert/strict";
import { chromium } from "playwright-core";
import { checkMenu } from "./action_menu.mjs";

const browser = await chromium.launch({ channel: "chrome" });
try {
  const url = "http://localhost:4000";
  const page = await browser.newPage({ baseURL: url });
  page.setDefaultTimeout(5000);
  await page.context().addCookies([{ url, name: "_ritmica_work", value: process.env.COOKIE }]);
  for (const width of [1440, 390]) {
    await page.setViewportSize({ width, height: 900 });
    let reference;
    for (const [path, menu] of [[process.env.NETWORK, "network-customers-more"], [process.env.CLIENTS, "clients-more"]]) {
      await page.goto(path);
      await page.locator(".phx-connected").first().waitFor();
      const geometry = await page.locator(".ops-clients .data-table").evaluate(table => {
        const card = table.closest(".work-card");
        const frame = table.closest(".data-table-scroll");
        const main = table.closest("main");
        const box = card.getBoundingClientRect();
        const header = table.tHead.getBoundingClientRect();
        const style = getComputedStyle(main);
        const row = table.tBodies[0].rows[0];
        return {
          inset: Math.round(box.left - main.getBoundingClientRect().left - parseFloat(style.paddingLeft)),
          right: Math.round(main.getBoundingClientRect().right - box.right - parseFloat(style.paddingRight)),
          top: Math.round(box.top - main.getBoundingClientRect().top),
          padding: style.padding,
          cells: getComputedStyle(row.cells[0]).padding,
          headerGap: Math.round(header.top - box.top),
          headerLeft: Math.round(header.left - box.left),
          radius: parseFloat(getComputedStyle(frame).borderTopLeftRadius),
          row: getComputedStyle(row).display
        };
      });
      assert.ok(Math.abs(geometry.inset) === 0);
      assert.ok(Math.abs(geometry.right) === 0);
      if (width > 760) {
        assert.equal(geometry.headerGap, 1);
        assert.equal(geometry.headerLeft, 1);
        assert.ok(geometry.radius > 0);
      }
      assert.equal(geometry.row, width > 760 ? "table-row" : "grid");
      if (reference) assert.deepEqual(geometry, reference);
      reference = geometry;
      const heading = page.locator(".admin-page-heading h1");
      const title = await heading.innerText();
      const more = page.locator("#" + menu);
      const search = page.locator('input[type="search"]:visible').first();
      const bounds = await more.boundingBox();
      const field = await search.boundingBox();
      assert.ok(Math.abs(bounds.y + bounds.height - field.y - field.height) <= 2, JSON.stringify({width, menu, bounds, field}));
      await checkMenu(more, /-more-menu$/, /^Дополнительно$/);
      await more.press("Enter");
      await page.keyboard.press("Tab");
      await page.locator("#" + menu + "-menu a:focus-visible").waitFor();
      await page.keyboard.press("Escape");
      const open = page.locator('[id^="client-open-"]').first();
      await open.press("Enter");
      await page.locator("#customer-card:modal").waitFor();
      assert.equal(await heading.innerText(), title);
      assert.equal(new URL(page.url()).pathname, new URL(path, url).pathname);
      await page.locator("#customer-card-panel-tab-contacts").click();
      await page.locator("#customer-consent").waitFor();
      await page.keyboard.press("Escape");
      await page.locator("#customer-card").waitFor({state: "detached"});
      await page.locator('[id^="client-open-"]:focus').waitFor();
      assert.equal(page.url(), url + path);
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
      if (path === process.env.CLIENTS) {
        await page.locator('[id^="client-edit-"]').first().click();
        await page.locator("#customer-edit-dialog:modal").waitFor();
        await page.keyboard.press("Escape");
        await page.locator('[id^="client-edit-"]:focus').waitFor();
        assert.equal(page.url(), url + path);
        await page.locator('[id^="client-edit-"]').first().click();
        await page.locator("#customer-editor input[name=name]").fill("Updated client " + width);
        await page.locator("#customer-editor").getByRole("button", { name: "Сохранить" }).click();
        await page.locator(".ops-client-link").filter({hasText: "Updated client " + width}).waitFor();
        await page.locator("#customer-edit-dialog").waitFor({state: "detached"});
        assert.equal(await page.locator("#customer-card").count(), 0);
      }
    }
  }
} finally {
  await browser.close();
}
