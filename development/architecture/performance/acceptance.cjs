// Run via visual-run.cjs against the unchanged synthetic demo.
const assert = require("node:assert/strict");
const base = "http://127.0.0.1:4000/admin/organizations/3/";
const schedule = "branches/1/personal-schedule?day=2026-12-17&series=30&record=147&record_kind=personal";

module.exports = async (browser, login) => {
  const auth = await browser.newContext();
  await login(await auth.newPage(), "sorella.owner");
  const storageState = await auth.storageState();
  await auth.close();
  for (const width of [390, 1440]) {
    for (const colorScheme of ["light", "dark"]) {
      const viewport = { width, height: width === 390 ? 844 : 900 };
      const context = await browser.newContext({ storageState, viewport, colorScheme });
      context.setDefaultTimeout(9000);
      const page = await context.newPage();
      const errors = [];
      page.on("pageerror", e => errors.push(e.message));
      const open = async path => {
        await page.goto(base + path);
        await page.waitForSelector(".phx-connected");
        assert.equal(await page.locator("html").getAttribute("data-theme"), colorScheme);
      };
      const enter = selector => page.locator(selector).first().press("Enter");
      const back = async selector => {
        await page.keyboard.press("Escape");
        await page.waitForSelector(selector + ":focus");
      };
      await open(schedule);
      const client = ".schedule-person-name a";
      await enter(client);
      await enter("#customer-card-panel-tab-products");
      await enter("#customer-passes-1");
      await enter("#finance-sheet-panel-tab-history");
      await page.waitForSelector("#finance-history-rows");
      await page.waitForURL(u => u.searchParams.get("tab") === "history");
      const copied = page.url();
      const tab = await context.newPage();
      await tab.goto(copied);
      await tab.waitForSelector(".phx-connected #finance-history-rows");
      await tab.keyboard.press("Escape");
      await tab.waitForSelector("#customer-passes-1");
      await tab.waitForSelector("#customer-card :focus");
      await tab.close();
      await page.reload();
      await page.waitForSelector(".phx-connected #finance-history-rows");
      await back("#customer-passes-1");
      await back(client);
      for (const [key, value] of new URL(base + schedule).searchParams)
        assert.equal(new URL(page.url()).searchParams.get(key), value);
      await enter("#schedule-participant-visit-61");
      await page.waitForSelector("#visit-sheet .detail-tabs");
      await page.keyboard.press("Escape");
      await page.waitForSelector("#schedule-session-drawer");
      await open("network/services?branch=1&service_info=3");
      const staff = '#service-info a[href*="/team/"]';
      await enter(staff);
      await enter("#staff-profile-screen .admin-page-heading a");
      await page.waitForSelector(staff + ":focus");
      await back("#open-service-3");

      // Drop the browser side of a live connection, then require a new join.
      let socket, joins = 0;
      let reconnect;
      await page.routeWebSocket(/live\/websocket/, ws => {
        socket = ws;
        joins++;
        ws.connectToServer();
        reconnect?.();
      });
      await open("branches/1/journal?day=2026-12-17&view=list");
      await enter("#journal-event-61");
      await page.waitForSelector("#visit-sheet .detail-tabs");
      const before = page.url();
      const count = joins;
      const next = new Promise(resolve => { reconnect = resolve; });
      await socket.close({ code: 4001 });
      await Promise.race([next, page.waitForTimeout(8000)]);
      await page.waitForSelector(".phx-connected #visit-sheet .detail-tabs");
      assert.ok(joins > count);
      assert.equal(page.url(), before);
      await back("#journal-event-61");
      const other = page.locator('[data-workspace-option]:not([aria-current])').first();
      const target = new URL(await other.getAttribute("href"), base);
      assert.equal(target.searchParams.get("day"), "2026-12-17");
      assert.match(target.pathname, /branches\/(?!1\/)\d+\/journal$/);
      await page.goto(target.href);
      await page.waitForSelector(".phx-connected #work-journal");
      assert.equal(new URL(page.url()).pathname, target.pathname);
      assert.deepEqual(errors, []);
      console.log(JSON.stringify({version: browser.version(), viewport, colorScheme,
        schedule: true, copiedHistory: true, service: true, branch: true, rejoinedVisit: true}));
      await context.close();
    }
  }
};
