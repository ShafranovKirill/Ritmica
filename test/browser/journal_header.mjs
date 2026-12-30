import assert from "node:assert/strict";
import { chromium } from "playwright-core";

const browser = await chromium.launch({ channel: "chrome" });
try {
  const url = "http://localhost:4000";
  const page = await browser.newPage({ baseURL: url });
  page.setDefaultTimeout(5000);
  await page.context().addCookies([{ url, name: "_ritmica_work", value: process.env.COOKIE }]);
  await page.goto(process.env.JOURNAL);
  await page.locator(".phx-connected").first().waitFor();
  const header = page.locator(".journal-topline");
  const mode = process.env.MODE;

  async function check(width, compact = false, windows = false, personal = false) {
    await page.setViewportSize({ width, height: 900 });
    const label = [mode, width, compact, windows].join(" ");
    const tabs = header.locator(".header-tabs:visible");
    const hasTabs = mode === "master" || compact || width <= 760;
    assert.equal(await tabs.count(), Number(hasTabs), label);
    const box = await header.boundingBox();
    const rail = await header.locator("[data-journal-rail]").boundingBox();
    const tools = await header.locator(".journal-header-icons").boundingBox();
    const date = await header.locator(".journal-days").boundingBox();
    assert.ok(Math.abs(rail.y - box.y - 16) < 1, label + " top inset");
    assert.ok(Math.abs(rail.y - tools.y) < 1, label + " tools");
    assert.ok(tools.x + tools.width <= box.x + box.width, label + " overflow");
    if (box.width <= (personal ? 1150 : 680)) {
      assert.ok(date.y >= rail.y + rail.height, label + " date row");
    } else {
      assert.ok(Math.abs(date.y - rail.y) < 1, label + " single row");
    }
    const action = await header.locator(windows ? ".journal-window-filters" : "#journal-new-booking").boundingBox();
    assert.ok(Math.abs(date.y - action.y) < 1 && action.x > date.x + date.width, label + " actions");
    const bottom = box.y + box.height;
    if (hasTabs) {
      const row = await tabs.boundingBox();
      assert.ok(Math.abs(row.y + row.height - bottom) < 1, label + " divider");
      assert.ok(row.y >= date.y + date.height + 11, label + " tab spacing");
    } else {
      assert.ok(Math.abs(bottom - date.y - date.height - 17) < 1, label + " bottom inset");
    }
  }

  for (const width of [1440, 1200, 1024, 940, 900, 768, 720, 680, 600, 390, 360, 320]) {
    await check(width);
  }
  for (const width of [390, 1440]) {
    await check(width);
    const trigger = header.locator("#journal-date-trigger");
    await trigger.press("Enter");
    await page.locator("#journal-date-calendar").waitFor();
    await page.keyboard.press("Escape");
    await page.locator("#journal-date-calendar").waitFor({ state: "hidden" });
    assert.ok(await trigger.evaluate(el => el === document.activeElement));
  }
  await header.locator("[data-journal-rail]").click();
  await page.locator(".journal-rail-compact").first().waitFor();
  await check(1440, true);
  if (mode === "pro") {
    await page.goto(process.env.JOURNAL + "&scope=personal");
    await page.locator(".phx-connected").first().waitFor();
    await header.locator(".journal-personal-title").waitFor({ state: "attached" });
    for (const width of [1440, 1024, 800, 390, 320]) await check(width, true, false, true);
  }
  if (mode === "master") {
    await header.locator("#journal-modes a").last().click();
    await page.waitForURL(/mode=windows/);
    for (const width of [1440, 390, 320]) await check(width, true, true);
  }
} finally {
  await browser.close();
}
