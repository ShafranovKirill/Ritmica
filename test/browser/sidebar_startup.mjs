import {assertBookingStyles} from "./booking_styles.mjs";
import assert from "node:assert/strict";
import { writeFile } from "node:fs/promises";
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

try {
  for (const width of [1440, 390]) {
    const page = await browser.newPage({ baseURL, viewport: { width, height: 800 } });
    await page.context().addCookies([cookie]);
    if (width === 390) await page.emulateMedia({ reducedMotion: "reduce" });
    const sidebarScript = "**/work-assets/workplace/sidebar.js";
    const workplaceScript = "**/work-assets/workplace.js";
    const calendarScript = "**/work-assets/vendor/event-calendar/event-calendar.min.js";
    const sidebar = hold();
    const workplace = hold();
    const calendar = hold();
    for (const [pattern, gate] of [
      [sidebarScript, sidebar], [workplaceScript, workplace], [calendarScript, calendar]
    ]) {
      await page.route(pattern, async route => {
        await gate.waiting;
        await route.continue();
      });
    }

    try {
      await page.goto("/admin", { waitUntil: "commit" });
      await page.locator("html.work-sidebar-loading").waitFor({ state: "attached" });
      const rail = page.locator("[data-journal-rail]");
      await rail.waitFor({ state: "attached" });
      const nav = page.locator("#workplace-sidebar");
      await nav.waitFor({ state: "attached" });
      assert.equal(await nav.getAttribute("aria-busy"), "true");
      await page.locator("#work-shell-startup").waitFor();
      assert.equal(await rail.isVisible(), false);
      assert(await page.locator(".work-startup-title").isVisible());
      assert(await page.locator(".work-startup-action").isVisible());
      const startup = await page.locator(".work-startup-heading").boundingBox();
      const pulses = await page.locator("#work-shell-startup").evaluate(el =>
        el.getAnimations({subtree: true}).filter(a => a.animationName === "work-first-frame-pulse").length);
      assert.equal(pulses, width === 390 ? 0 : 4);
      if (width === 390) {
        assert.equal(await page.locator(".work-startup-rail").isVisible(), false);
        assert.equal(await page.locator(".work-startup-toggle").evaluate(el => getComputedStyle(el).animationName), "none");
      }

      sidebar.release();
      await page.locator("html.work-sidebar-ready").waitFor({ state: "attached" });
      try { await rail.waitFor({timeout: 10000}); }
      catch (error) {
        const status = await page.evaluate(() => ({
          classes: document.documentElement.className,
          links: [...document.querySelectorAll("link[data-workplace-style],link[data-workplace-shell-style]")].map(link => [link.getAttribute("href"), link.media, Boolean(link.sheet)]),
          callback: typeof window.ritmicaStyleSettled
        }));
        throw new Error(JSON.stringify(status), {cause: error});
      }
      assert.equal(await nav.getAttribute("aria-busy"), null);
      const heading = await page.locator(".admin-page-heading").boundingBox();
      for (const edge of ["x", "y", "width", "height"]) {
        assert(Math.abs(startup[edge] - heading[edge]) <= 1, JSON.stringify({width, edge, startup, heading}));
      }
      // The local SVG symbol has actual drawn geometry before the rest of the JS loads.
      const geometry = await rail.locator("svg use").evaluate(el => {
        const symbol = document.querySelector(el.getAttribute("href"));
        const box = el.getBBox();
        return {href: el.getAttribute("href"), tag: symbol?.tagName, width: box.width, height: box.height};
      });
      assert(geometry.tag === "symbol" && geometry.width > 0 && geometry.height > 0, JSON.stringify({viewport: width, ...geometry}));
      assert.equal(await page.locator(".phx-connected").count(), 0);

      await rail.click();
      const shell = page.locator(".work-shell");
      const state = width === 1440 ? "journal-rail-compact" : "sidebar-expanded";
      assert(await shell.evaluate((el, state) => el.classList.contains(state), state));
      assert.equal(await rail.getAttribute("aria-expanded"), width === 1440 ? "false" : "true");

      workplace.release();
      calendar.release();
      await page.locator(".phx-connected").first().waitFor();
      assert.equal(await page.evaluate(() => performance.getEntriesByName("ritmica-workplace-ready").length), 1);
      await assertBookingStyles(page);
      assert(await shell.evaluate((el, state) => el.classList.contains(state), state));
      if (width === 390) {
        assert(await page.locator(".work-workspace").first().evaluate(el => el.inert));
        await page.keyboard.press("Escape");
        assert.equal(await nav.isVisible(), false);
        assert.equal(await rail.getAttribute("aria-expanded"), "false");
        assert(await rail.evaluate(el => el === document.activeElement));
      } else {
        // The saved compact width must already be applied while the module is held on reload.
        await page.unroute(sidebarScript);
        const reload = hold();
        await page.route(sidebarScript, async route => {
          await reload.waiting;
          await route.continue();
        });
        try {
          await page.reload({ waitUntil: "commit" });
          await page.locator("html.work-sidebar-loading .work-shell.journal-rail-compact").waitFor({state: "attached"});
          const startupRail = page.locator(".work-startup-rail");
          await startupRail.waitFor();
          assert((await startupRail.boundingBox()).width < 80);
        } finally {
          reload.release();
        }
      }
    } finally {
      sidebar.release();
      workplace.release();
      calendar.release();
      await page.close();
    }
  }

  const failed = await browser.newPage({ baseURL, viewport: {width: 390, height: 800} });
  await failed.context().addCookies([cookie]);
  await failed.route("**/work-assets/workplace/sidebar.js", route => route.abort());
  await failed.goto("/admin");
  await failed.locator("html.work-sidebar-failed").waitFor({state: "attached"});
  await failed.locator("#workplace-sidebar .work-nav-item").first().waitFor();
  assert(await failed.locator("#workplace-sidebar .work-nav-item").first().isVisible());
  assert.equal(await failed.locator("[data-journal-rail]").isVisible(), false);
  await failed.close();

  // Failure of an auxiliary stylesheet still permits access to the page.
  const auxiliaryFailure = await browser.newPage({baseURL});
  await auxiliaryFailure.context().addCookies([cookie]);
  await auxiliaryFailure.route("**/work-assets/workplace/toast.css", route => route.abort());
  await auxiliaryFailure.goto("/admin");
  await auxiliaryFailure.locator(".work-main").waitFor();
  await auxiliaryFailure.locator(".phx-connected").first().waitFor();
  await auxiliaryFailure.close();

  // CDP cold-cache Fast 3G: capture the real painted skeleton while both initial
  // layout marks are still absent, then measure the stages.
  const colorScheme = process.env.RITMICA_3G_SCHEME || "dark";
  const slow = await browser.newPage({baseURL, viewport: {width: 1440, height: 800}, colorScheme});
  const resourceFailures = [];
  slow.on("requestfailed", request => {
    resourceFailures.push({url: request.url(), error: request.failure()?.errorText});
  });
  slow.on("response", response => {
    if (response.status() >= 400) resourceFailures.push({url: response.url(), status: response.status()});
  });
  await slow.context().addCookies([cookie]);
  const cdp = await slow.context().newCDPSession(slow);
  await cdp.send("Network.enable");
  await cdp.send("Network.setCacheDisabled", {cacheDisabled: true});
  await cdp.send("Network.emulateNetworkConditions", {
    offline: false,
    latency: Number(process.env.RITMICA_3G_LATENCY || 150),
    downloadThroughput: Number(process.env.RITMICA_3G_DOWNLOAD || 200000),
    uploadThroughput: Number(process.env.RITMICA_3G_UPLOAD || 93750),
    connectionType: "cellular3g"
  });
  await slow.goto("/admin", {waitUntil: "commit"});
  await slow.locator("#work-shell-startup").waitFor();
  await slow.waitForFunction(() => performance.getEntriesByName("first-contentful-paint").length > 0);
  assert(await slow.locator("#work-shell-startup").isVisible());
  assert.equal(await slow.evaluate(() => performance.getEntriesByName("ritmica-workplace-styles-ready").length), 0);
  assert.equal(await slow.locator("html").getAttribute("data-theme"), colorScheme);
  if (process.env.RITMICA_3G_SCREENSHOT) {
    await slow.screenshot({path: process.env.RITMICA_3G_SCREENSHOT});
  }
  await slow.locator("[data-journal-rail]").waitFor({timeout: 45000});
  await slow.locator(".work-main").waitFor({timeout: 45000});
  const startupDiagnostics = async () => JSON.stringify({
    resourceFailures,
    links: await slow.locator("link[data-workplace-style],link[data-workplace-shell-style]").evaluateAll(
      links => links.map(link => ({href: link.getAttribute("href"), media: link.media, sheet: Boolean(link.sheet)})))
  });
  assert.equal(await slow.evaluate(() => performance.getEntriesByName("ritmica-workplace-sidebar-failed").length), 0, await startupDiagnostics());
  assert.equal(await slow.locator("html.work-styles-degraded").count(), 0, await startupDiagnostics());
  const timings = await slow.evaluate(() => Object.fromEntries(
    ["first-contentful-paint", "ritmica-workplace-shell-ready", "ritmica-workplace-styles-ready", "ritmica-workplace-ready"]
    .map(name => [name, Math.round(performance.getEntriesByName(name)[0].startTime)])
  ));
  assert(timings["first-contentful-paint"] < timings["ritmica-workplace-shell-ready"]);
  assert(timings["ritmica-workplace-shell-ready"] <= timings["ritmica-workplace-ready"]);
  if (process.env.RITMICA_3G_SCREENSHOT) {
    await writeFile(process.env.RITMICA_3G_SCREENSHOT + ".json", JSON.stringify(timings, null, 2));
  }
  await slow.close();

  const noScript = await browser.newContext({baseURL, javaScriptEnabled: false, viewport: {width: 390, height: 800}});
  await noScript.addCookies([cookie]);
  const page = await noScript.newPage();
  await page.goto("/admin");
  assert(await page.locator("#workplace-sidebar .work-nav-item").first().isVisible());
  assert.equal(await page.locator("[data-journal-rail]").isVisible(), false);
  await noScript.close();
} finally {
  await browser.close();
}
