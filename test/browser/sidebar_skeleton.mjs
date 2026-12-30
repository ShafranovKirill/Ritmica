import {assertBookingStyles} from "./booking_styles.mjs";
import assert from "node:assert/strict";
import { chromium } from "playwright-core";

const browser = await chromium.launch({ channel: "chrome" });
const baseURL = "http://localhost:4000";
const cookie = {
  url: baseURL, name: "_ritmica_work", value: process.env.OPERATOR_COOKIE
};

function hold() {
  let release;
  const waiting = new Promise(resolve => { release = resolve; });
  return { waiting, release };
}

async function visibleBoxes(locator) {
  const boxes = [];
  for (const element of await locator.all()) {
    if (await element.isVisible()) boxes.push(await element.boundingBox());
  }
  return boxes;
}

async function assertHeaderHeights(page) {
  const controls = page.locator(".work-startup-toggle,.work-startup-title,.work-startup-action,.work-startup-tabs > *,.work-startup-journal-controls > *,.work-startup-journal-tools > *");
  const heights = (await visibleBoxes(controls)).map(box => box.height);
  assert(heights.length >= 2 && heights.every(height => Math.abs(height - heights[0]) < 1),
    JSON.stringify(heights));
}

function assertAligned(actual, skeleton, tolerance = 5) {
  for (const field of ["x", "y", "width", "height"]) {
    assert(Math.abs(actual[field] - skeleton[field]) <= tolerance, JSON.stringify({field, actual, skeleton}));
  }
}

try {
  // Keep the entire page CSS entry pending. Both the actual header and the
  // sidebar must already work, without exposing unstyled page content.
  for (const width of [1440, 390]) {
    const page = await browser.newPage({baseURL, viewport: {width, height: 800}});
    await page.context().addCookies([cookie]);
    const css = hold();
    const browserSidebar = hold();
    await page.route("**/work-assets/workplace.css", async route => {
      await css.waiting;
      await route.continue();
    });
    await page.route("**/work-assets/workplace/sidebar.js", async route => {
      await browserSidebar.waiting;
      await route.continue();
    });
    try {
      await page.goto("/admin", {waitUntil: "commit"});
      await page.locator("#work-shell-startup").waitFor();
      await page.waitForFunction(() => performance.getEntriesByName("first-contentful-paint").length > 0);
      assert.equal(await page.locator(".work-main").isVisible(), false);
      assert(await page.locator(".work-startup-heading").isVisible());
      await page.locator(".work-sidebar-footer").waitFor({state: "attached"});
      await assertHeaderHeights(page);
      assert.equal(await page.locator(".work-startup-calendar").isVisible(), false);
      const skeletonRows = await visibleBoxes(page.locator(".work-startup-row"));
      const skeletonAccount = (await visibleBoxes(page.locator(".work-startup-account")))[0];
      if (width === 1440 && process.env.RITMICA_SKELETON_ADMIN) {
        await page.screenshot({path: process.env.RITMICA_SKELETON_ADMIN});
      }
      browserSidebar.release();

      const rail = page.locator("[data-journal-rail]");
      await rail.waitFor();
      await page.locator(".work-page-title h1").waitFor();
      await page.locator("#connect-owner").waitFor();
      assert.equal(await page.locator(".work-main").isVisible(), false);
      assert.equal(await page.locator("#work-shell-startup").isVisible(), false);
      assert.equal(await page.locator(".phx-connected").count(), 0);
      if (width === 1440) {
        const rows = await visibleBoxes(page.locator(".work-sidebar-nav > .work-nav-group > .work-nav-item"));
        assert.equal(rows.length, skeletonRows.length);
        for (let index = 0; index < rows.length; index++) assertAligned(rows[index], skeletonRows[index]);
        assertAligned(await page.locator(".work-account-trigger").boundingBox(), skeletonAccount);
      }
      const header = page.locator(".admin-page-heading");
      const earlyHeader = await header.boundingBox();
      if (width === 1440 && process.env.RITMICA_SIDEBAR_SCREENSHOT) {
        await page.screenshot({path: process.env.RITMICA_SIDEBAR_SCREENSHOT});
      }
      await rail.click();
      const state = width === 1440 ? "journal-rail-compact" : "sidebar-expanded";
      assert(await page.locator(".work-shell").evaluate((el, name) => el.classList.contains(name), state));
      await (width === 1440 ? rail : page.locator("[data-sidebar-toggle]")).click();

      css.release();
      await page.locator(".work-main").waitFor();
      await page.locator(".phx-connected").first().waitFor();
      const readyHeader = await header.boundingBox();
      assert(Math.abs(earlyHeader.x - readyHeader.x) <= 2 && Math.abs(earlyHeader.height - readyHeader.height) <= 2,
        JSON.stringify({width, earlyHeader, readyHeader}));
    } finally {
      browserSidebar.release();
      css.release();
      await page.close();
    }
  }


  // Calendar, location picker and menu skeletons mirror the normal, mobile and
  // compact journal. The page CSS remains pending while the real shell appears.
  for (const [width, compact] of [[900, false], [390, false], [1440, true], [1440, false]]) {
    const page = await browser.newPage({baseURL, viewport: {width, height: 800}});
    await page.context().addCookies([{...cookie, value: process.env.STAFF_COOKIE}]);
    if (compact) await page.addInitScript(() => sessionStorage.setItem("work-rail-compact", "true"));
    let css = hold();
    let sidebar = hold();
    await page.route("**/work-assets/workplace.css", async route => {
      await css.waiting;
      await route.continue();
    });
    await page.route("**/work-assets/workplace/sidebar.js", async route => {
      await sidebar.waiting;
      await route.continue();
    });
    try {
      await page.goto(process.env.JOURNAL_PATH, {waitUntil: "commit"});
      const realCalendar = page.locator("#sidebar-journal-calendar");
      await realCalendar.waitFor({state: "attached"});
      await page.locator(".work-sidebar-footer").waitFor({state: "attached"});
      const skeletonCalendar = page.locator(".work-startup-calendar");
      await page.locator(".work-startup-heading").waitFor();
      await assertHeaderHeights(page);
      const internal = await page.locator(".journal-modes").count() > 0;
      const siblings = await page.locator(".journal-topline .page-routes").count() > 0;
      const hasTabs = internal || (siblings && (compact || width <= 760));
      assert.equal(await page.locator(".work-startup-tabs").isVisible(), hasTabs);
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1));
      const showCalendar = width > 760 && !compact;
      assert.equal(await skeletonCalendar.isVisible(), showCalendar);
      assert.equal(await page.locator(".work-startup-children,.work-startup-child").count(), 0);
      assert(await page.locator(".work-sidebar-nav details[open]").count() > 0);
      if (width > 760) {
        const topLevelRows = await page.locator(".work-sidebar-nav > .work-nav-group").count();
        assert.equal((await visibleBoxes(page.locator(".work-startup-row"))).length, topLevelRows);
      }
      const calendarBox = showCalendar ? await skeletonCalendar.boundingBox() : null;
      if (showCalendar) {
        const weeks = Number(await realCalendar.getAttribute("data-startup-weeks"));
        assert.equal((await visibleBoxes(page.locator(".work-startup-calendar-day"))).length, weeks * 7);
        assert.equal(await page.locator(".work-startup-calendar-header > *").count(), 1);
        assert.equal(await page.locator(".work-startup-calendar-weekdays,.work-startup-calendar-day > *").count(), 0);
        const dot = await page.locator(".work-startup-calendar-day").first().evaluate(element => {
          const mark = getComputedStyle(element, "::before");
          return [mark.width, mark.height, mark.borderRadius, getComputedStyle(element).backgroundColor];
        });
        assert.deepEqual(dot, ["6px", "6px", "50%", "rgba(0, 0, 0, 0)"]);
        assert(await page.locator(".work-startup-context").isVisible());
        if (width === 1440 && process.env.RITMICA_SKELETON_JOURNAL) {
          await page.screenshot({path: process.env.RITMICA_SKELETON_JOURNAL});
        }
      }
      const skeletonRow = (await visibleBoxes(page.locator(".work-startup-row")))[0];
      sidebar.release();
      await page.locator(".journal-topline").waitFor();
      assert.equal(await page.locator(".journal-topline .header-tabs:visible").count(), Number(hasTabs));
      assert.equal(await realCalendar.isVisible(), showCalendar);
      if (showCalendar) {
        assertAligned(await realCalendar.boundingBox(), calendarBox, 6);
        const firstGroup = page.locator(".work-sidebar-nav > .work-nav-group").first();
        assertAligned(await firstGroup.locator(".work-nav-item").first().boundingBox(), skeletonRow, 8);
        if (width === 1440 && process.env.RITMICA_SKELETON_JOURNAL) {
          await page.screenshot({path: process.env.RITMICA_SKELETON_JOURNAL + ".ready.png"});
        }
      }
      if (compact) {
        assert((await page.locator("#workplace-sidebar").boundingBox()).width < 80);
      }
      css.release();
      await page.locator(".phx-connected").first().waitFor();
      await assertBookingStyles(page);
      if (showCalendar && width === 1440) {
        // The account menu enables quick navigation. A reload must reveal the
        // corresponding shortcut tiles in the first frame.
        await page.locator(".work-account-trigger").click();
        await page.locator("#work-account-menu [phx-click='panel-toggle'][phx-value-enabled='true']").click();
        await page.locator(".branch-quick-panel").waitFor();
        assert.equal(await page.locator(".journal-topline .header-tabs:visible").count(), Number(internal || siblings));
        css = hold();
        sidebar = hold();
        await page.reload({waitUntil: "commit"});
        await page.locator(".branch-panel-grid").waitFor({state: "attached"});
        await page.locator(".work-startup-shortcuts").waitFor();
        assert.equal(await page.locator(".work-startup-tabs").isVisible(), internal || siblings);
        const shortcuts = await visibleBoxes(page.locator(".work-startup-shortcut"));
        assert.equal(shortcuts.length, await page.locator(".branch-panel-shortcut").count());
        sidebar.release();
        await page.locator(".branch-panel-shortcut").first().waitFor();
        assertAligned(await page.locator(".branch-panel-shortcut").first().boundingBox(), shortcuts[0], 8);
        css.release();
      }
    } finally {
      sidebar.release();
      css.release();
      await page.close();
    }
  }

} finally {
  await browser.close();
}
