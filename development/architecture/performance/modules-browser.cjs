// Local synthetic fixtures. Supply the existing test login helper without storing credentials.
const assert = require("node:assert/strict");
module.exports = async function check(browser, login) {
  const runs = [];
  const root = "http://127.0.0.1:4000/admin/organizations/3/";
  for (const role of ["owner", "admin"]) {
    const auth = await browser.newContext();
    await login(await auth.newPage(), "sorella." + role);
    for (const width of role === "owner" ? [390,1440,639,640,641] : [390,1440]) {
      for (const colorScheme of ["light","dark"]) {
        const viewport = {width, height:width === 390 ? 844 : 900};
        const p = await browser.newPage({viewport,colorScheme,storageState:await auth.storageState()});
        p.setDefaultTimeout(6000);
        const routes = [];
        const open = async (path,selector) => {
          await p.goto(root + path);
          await p.waitForSelector(".phx-connected");
          await p.waitForSelector(selector);
          assert.equal(await p.locator("html").getAttribute("data-theme"),colorScheme);
          assert.equal(await p.locator("#workplace-sidebar").count(),1);
          routes.push({path,overflow:await p.evaluate(()=>document.documentElement.scrollWidth-innerWidth)});
        };
        await open("branches/1/journal?day=2026-12-17&view=list&color=space","#work-journal");
        const visit = p.locator("#journal-event-61");
        await visit.waitFor();
        await visit.press("Enter");
        await p.waitForSelector("#visit-sheet");
        await p.keyboard.press("Tab");
        await p.keyboard.press("Shift+Tab");
        await p.keyboard.press("Escape");
        await p.waitForSelector("#journal-event-61:focus");
        assert.equal(new URL(p.url()).searchParams.get("color"),"space");
        await open("online-booking","#publication-title");
        if (role === "owner") {
          await open("network/services","#studio-service-filters");
          await open("branches/1/journal?day=2026-12-17&mode=windows","#work-journal");
          await open("branches/1/groups?day=2026-12-22&record_kind=group&record=196&record_tab=history",".history-day");
          await p.reload();
          await p.waitForSelector(".phx-connected .history-day");
          await open("branches/1/personal-schedule?day=2026-12-17","#group-create");
          await p.locator("#group-create").press("Enter");
          const menu = p.locator("#group-series-form [role=combobox]").first();
          await menu.press("Enter");
          await p.waitForSelector("#group-series-form [role=combobox][aria-expanded=true]");
          await p.keyboard.press("ArrowDown");
          await p.keyboard.press("Escape");
          await p.waitForSelector("#group-series-form [role=combobox]:focus");
          await p.keyboard.press("Escape");
          await p.waitForSelector("#group-create:focus");
        }
        runs.push({role,viewport,colorScheme,routes});
        console.log(role,width,colorScheme,routes.map(r=>r.overflow));
        await p.close();
      }
    }
    await auth.close();
  }
  require("node:fs").writeFileSync(__dirname+"/modules-browser.json",JSON.stringify({browser:browser.version(),runs},null,2)+"\n");
};
