// Local demo only. login(page, role) signs in a synthetic owner or branch admin.
const assert = require("node:assert/strict");
const checkEditors = require("./editor-browser.cjs");
const base = "http://127.0.0.1:4000/admin/organizations/3/";

async function open(page, path) {
  await page.goto(base + path);
  await page.waitForSelector(".phx-connected");
}

async function schedules(page) {
  for (const kind of ["groups", "personal-schedule"]) {
    await open(page, "branches/1/" + kind + "?day=2026-12-17");
    const add = page.locator("#group-create");
    assert.ok(await add.getAttribute("aria-label"));
    await add.press("Enter");
    const menu = page.locator("#group-series-form [role=combobox]").first();
    await menu.press("Enter");
    await page.waitForSelector("#group-series-form [role=combobox][aria-expanded=true]");
    await page.keyboard.press("ArrowDown");
    await page.keyboard.press("Escape");
    await page.waitForSelector("#group-series-form [role=combobox]:focus");
    await page.keyboard.press("Escape");
    await page.waitForSelector("#group-create:focus");
  }
}

async function switchAccount(context, page, login) {
  await open(page, "network/team");
  await page.locator("#add_performer-trigger").press("Enter");
  const name = page.locator("#editor-performer-new input[name=name]");
  await name.pressSequentially("Sample");
  const prompts = [];
  page.on("dialog", async dialog => {
    prompts.push(dialog.type());
    await dialog.dismiss();
  });
  const other = await context.newPage();
  await login(other, "admin");
  await page.waitForURL("http://127.0.0.1:4000/admin/sign-in");
  assert.equal(await name.count(), 0);
  assert.deepEqual(prompts, []);
}

module.exports = async function checkAccess(browser, login) {
  const runs = [];
  for (const user of ["admin", "owner"]) {
    const auth = await browser.newContext();
    const first = await auth.newPage();
    await login(first, user);
    const widths = user === "owner" ? [390, 1440, 639, 640, 641] : [390, 1440];
    for (const width of widths) {
      for (const colorScheme of ["light", "dark"]) {
        const viewport = {width, height: width === 390 ? 844 : 900};
        const page = await browser.newPage({storageState: await auth.storageState(), viewport, colorScheme});
        page.setDefaultTimeout(6000);
        if (user === "owner") {
          await checkEditors(page);
          await schedules(page);
          await open(page, "finance/passes?branch=1");
          await page.waitForSelector("#finance-benefit-filters");
        } else {
          await open(page, "network/branches");
          assert.equal(await page.locator("#editor-branch-new").count(), 0);
        }
        await open(page, "operations/clients?branch=1&client=1&tab=notes");
        await page.reload();
        await page.waitForSelector(".phx-connected");
        const note = page.locator(".entity-notes textarea[name=body]").first();
        await note.fill("Длинное название ".repeat(8));
        await note.press("Tab");
        await page.keyboard.press("Shift+Tab");
        assert.ok(await note.evaluate(n => n === document.activeElement));
        await note.fill("");
        assert.equal(await page.locator("html").getAttribute("data-theme"), colorScheme);
        await page.close();
        runs.push({user, viewport, colorScheme});
      }
    }
    if (user === "owner") await switchAccount(auth, first, login);
    await auth.close();
  }
  return {version: browser.version(), runs, dirtyEditorOnAccountChange: "closed without prompt"};
};
