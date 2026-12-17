// Same local fixtures as access-browser.cjs. No successful form submission.
const assert = require("node:assert/strict");
const base = "http://127.0.0.1:4000/admin/organizations/3/";
module.exports = async function check(browser, login) {
  const runs = [];
  for (const role of ["owner", "admin"]) {
    const auth = await browser.newContext();
    await login(await auth.newPage(), "sorella." + role);
    for (const width of role === "owner" ? [390,1440,639,640,641] : [390,1440]) {
      for (const colorScheme of ["light","dark"]) {
        const viewport = {width, height:width === 390 ? 844 : 900};
        const p = await browser.newPage({viewport,colorScheme,storageState:await auth.storageState()});
        p.setDefaultTimeout(6000);
        const open = async path => {
          await p.goto(base + path);
          await p.waitForSelector(".phx-connected");
          assert.equal(await p.locator("html").getAttribute("data-theme"),colorScheme);
        };
        const counts = [];
        const history = async n => {
          const rows = p.locator(".history-day li");
          await rows.first().waitFor();
          assert.equal(await rows.count(),n);
          assert.ok(await rows.evaluateAll(nodes => nodes.every(el =>
            el.scrollWidth <= el.clientWidth+1 && el.querySelector("time[datetime]") &&
            el.querySelector(".history-meta span").textContent.trim())));
          assert.ok(await p.evaluate(()=>document.documentElement.scrollWidth <= innerWidth+1));
          counts.push(n);
        };
        await open("finance/passes?branch=1");
        const row = p.locator("#finance-row-1");
        await row.press("Enter");
        const tab = p.locator("#finance-sheet-panel-tab-history");
        await tab.press("Enter");
        await history(1);
        await tab.focus();
        await p.keyboard.press("Tab");
        await p.keyboard.press("Shift+Tab");
        assert.ok(await tab.evaluate(el=>el.matches(":focus-visible")));
        await p.keyboard.press("Escape");
        await p.waitForSelector("#finance-row-1:focus");
        await open("finance/certificates?branch=1&detail=1&tab=history");
        await history(1);
        await p.reload();
        await p.waitForSelector(".phx-connected");
        await history(1);
        await open("visits/61?tab=history");
        await history(1);
        await open("operations/clients?branch=1&client=1&tab=loyalty");
        await p.waitForSelector("#customer-bonus-rows .work-hint");
        if (role === "owner") {
          await open("branches/1/groups?day=2026-12-22&series=49&series_section=history");
          await history(5);
          await open("branches/1/groups?day=2026-12-22&record_kind=group&record=196&record_tab=history");
          await history(3);
          await open("settings/service?section=audit&branch=1&all_dates=1");
          assert.equal(await p.locator(".audit-list a").count(),30);
          await p.locator(".audit-list a").first().press("Enter");
          await history(1);
          await open("branches/1/personal-schedule?day=2026-12-17");
          await p.locator("#group-create").press("Enter");
          const menu = p.locator("#group-series-form [role=combobox]").first();
          await menu.press("Enter");
          await p.waitForSelector("#group-series-form [role=combobox][aria-expanded=true]");
          await p.keyboard.press("ArrowDown");
          await p.keyboard.press("Escape");
          await p.waitForSelector("#group-series-form [role=combobox]:focus");
          await p.keyboard.press("Escape");
          await p.waitForSelector("#group-create:focus");
          await open("operations/clients?branch=1&client=1&tab=edit");
          const name = p.locator("#customer-editor input[name=name]");
          const value = "Длинное имя ".repeat(10).trim();
          await name.fill(value);
          await p.locator("#customer-editor input[name=phone]").fill("abc");
          await p.locator("#customer-editor .work-primary").first().press("Enter");
          await p.waitForSelector("#customer-editor [aria-invalid=true]");
          assert.equal(await name.inputValue(),value);
        } else {
          await open("settings/service?section=audit&branch=1&all_dates=1");
          assert.equal(await p.locator(".audit-list a").count(),0);
        }
        runs.push({role,viewport,colorScheme,counts});
        console.log(role,width,colorScheme,counts.join(","));
        await p.close();
      }
    }
    await auth.close();
  }
  require("node:fs").writeFileSync(__dirname+"/history-browser.json",JSON.stringify({browser:browser.version(),runs},null,2)+"\n");
};
