const assert = require("node:assert/strict");
const fs = require("node:fs");
const origin = "http://sorella-space.example.test:4000";
const base = "http://127.0.0.1:4000/admin/organizations/3/";

async function guest(p, theme, kind) {
  // Route only the demo's published hostname to the existing local endpoint.
  await p.route(origin + "/**", async (route) => {
    const req = route.request();
    assert.equal(req.method(), "GET");
    if (req.url() === origin + "/fixture") {
      const embed = fs.readFileSync("tmp/v8/" + theme + kind + ".html", "utf8");
      return route.fulfill({
        contentType: "text/html",
        body: '<!doctype html><div style="width:290px">' + embed + "</div>",
      });
    }
    const response = await route.fetch({
      url: req.url().replace("sorella-space.example.test", "127.0.0.1"),
      headers: { ...req.headers(), host: "sorella-space.example.test:4000" },
    });
    await route.fulfill({ response });
  });
  assert.equal((await p.goto(origin + "/form")).status(), 200);
  await p.getByRole("button", { name: /Центр/ }).press("Enter");
  assert.doesNotMatch(
    await p.locator("body").innerText(),
    /work_token|internal_notes|password_hash/,
  );
  await p.goto(origin + "/fixture");
  const button = p.locator("[data-ritmica-booking] > button");
  await button.evaluate((el) => (el.textContent = "Записаться".repeat(12)));
  await p.keyboard.press("Tab");
  assert(
    await button.evaluate(
      (el) =>
        el.matches(":focus-visible") &&
        getComputedStyle(el).outlineStyle !== "none" &&
        el.scrollWidth <= el.clientWidth + 1,
    ),
  );
  await button.press("Enter");
  await p.waitForSelector("dialog[open]");
  await p
    .frameLocator("iframe")
    .getByRole("button", { name: /Центр/ })
    .waitFor();
  await p.keyboard.press("Escape");
  await p.waitForSelector("[data-ritmica-open]:focus");
}
module.exports = async (browser, login) => {
  for (const width of [390, 1440])
    for (const colorScheme of ["light", "dark"]) {
      const opts = {
        viewport: { width, height: width === 390 ? 844 : 900 },
        colorScheme,
      };
      const p = await browser.newPage(opts);
      p.setDefaultTimeout(5000);
      const mode = process.argv[3];
      if (mode === "operator") {
        await login(p, "owner");
        await p.goto("http://127.0.0.1:4000/operator/counterparties");
        await p.waitForSelector(".phx-connected");
        await p.locator("#new-party").press("Enter");
        await p.waitForSelector("#counterparty-form");
        await p.keyboard.press("Escape");
        await p.waitForSelector("#new-party:focus");
      } else if (mode === "guest") {
        await guest(p, colorScheme, width === 390 ? "custom" : "floating");
      } else {
        await login(p, "sorella.owner");
        const open = async (path) => {
          await p.goto(base + path);
          await p.waitForSelector(".phx-connected");
        };
        if (mode === "editors") await require("./editor-browser.cjs")(p);
        if (mode === "reset") {
          for (const section of [
            "crm/funnel",
            "crm/segments",
            "operations/clients",
            "settings/services",
            "crm/loyalty",
            "crm/bonuses",
          ]) {
            const q = section.startsWith("crm") ? "name" : "q";
            await open(
              section +
                "?branch=1&" +
                q +
                "=ZZZZZ" +
                (section === "settings/services" ? "" : "&sort=name"),
            );
            const reset = p.locator("main .work-empty a");
            await reset.press("Enter");
            await p.waitForURL((u) => !u.searchParams.has(q));
            const args = new URL(p.url()).searchParams;
            assert.equal(args.get("branch"), "1");
            if (section !== "settings/services")
              assert.equal(args.get("sort"), "name");
            if (section === "crm/funnel")
              assert.equal(args.get("stage"), "all");
          }
        }
        if (mode === "wide") {
          await open("finance/payments?branch=1&all_dates=1");
          const status = p.locator(".finance-table tbody .work-badge").first();
          await status.evaluate(
            (el) => (el.textContent = "ОжидаетПодтверждения".repeat(5)),
          );
          assert(
            await status.evaluate((el) => el.scrollWidth <= el.clientWidth + 1),
          );
          await open("network/customers?branch=1");
          const exportLink = p.locator("#network-register-export");
          assert((await exportLink.getAttribute("href")).includes("export"));
          const table = p.locator(".network-register-table");
          await table.evaluate((el) => (el.style.minWidth = "1800px"));
          const end = await table.evaluate((el) => {
            const box = el.closest(".report-table");
            box.scrollLeft = box.scrollWidth;
            return (
              box.scrollLeft > 0 &&
              box.scrollLeft + box.clientWidth >= box.scrollWidth - 1 &&
              document.documentElement.scrollWidth === innerWidth
            );
          });
          assert(end);
          const last = table.locator("tbody tr").first().locator("a").last();
          await last.focus();
          assert(
            await last.evaluate(
              (el) =>
                el.matches(":focus") &&
                el.getBoundingClientRect().right <= innerWidth,
            ),
          );
        }
        if (mode === "keys") {
          await open("branches/1/personal-schedule?day=2026-12-17");
          await p.locator("#group-create").press("Enter");
          const menu = p.locator("#group-series-form [role=combobox]").first();
          await menu.press("Enter");
          await p.waitForSelector(
            "#group-series-form [role=combobox][aria-expanded=true]",
          );
          await p.waitForSelector(
            "#group-series-form [role=listbox] input:focus",
          );
          await p.keyboard.press("Escape");
          await p.waitForSelector("#group-series-form [role=combobox]:focus");
          await p.keyboard.press("Escape");
          await p.waitForSelector("#group-create:focus");
          await open("operations/clients?branch=1");
          const sort = p.locator("#customer-search .list-sort [role=combobox]");
          await sort.press("Enter");
          await p.waitForSelector(
            "#customer-search [role=listbox] input:focus",
          );
          await p.keyboard.press("ArrowDown");
          await p.waitForURL((u) => u.searchParams.get("sort") === "newest");
          assert.equal(
            await sort.getAttribute("aria-description"),
            "Сначала новые",
          );
          await open("network/branches?branch=1&edit_branch=1&panel=spaces");
          const rows = p.locator("#space-order article:visible");
          await rows.first().waitFor();
          if ((await rows.count()) < 2)
            await p.locator("#add-space").press("Enter");
          await rows.nth(1).waitFor();
          const first = await rows.first().getAttribute("id");
          await rows.first().locator(".order-grip").press("Alt+ArrowDown");
          await p.waitForFunction(
            (id) =>
              document.querySelector("#space-order article:not([hidden])")
                .id !== id,
            first,
          );
          await p.locator("#" + first + " .order-grip").press("Alt+ArrowUp");
          await p.waitForFunction(
            (id) =>
              document.querySelector("#space-order article:not([hidden])")
                .id === id,
            first,
          );
        }
        if (mode === "panels") {
          await open("network/branches?branch=1");
          for (const id of ["add_branch-trigger", "sidebar-add-branch"]) {
            if (id === "sidebar-add-branch")
              await p.locator(".work-branch-trigger").press("Enter");
            await p.locator("#" + id).press("Enter");
            await p.waitForSelector("#branch-create-dialog #editor-branch-new");
            await p.keyboard.press("Escape");
            await p.waitForSelector("#branch-create-dialog", {
              state: "detached",
            });
          }
          await open("network/branches?branch=1&edit_branch=1&panel=spaces");
          await p.waitForSelector("#space-order");
          await open("reports/branch_report?branch=1");
          const number = p.locator("#report-revenue td.finance-number").first();
          await number.evaluate(
            (el) => (el.textContent = "−12345678901234567890,99 ₽"),
          );
          assert(
            await number.evaluate(
              (el) =>
                el.scrollWidth <= el.clientWidth + 1 &&
                getComputedStyle(el).fontVariantNumeric.includes(
                  "tabular-nums",
                ),
            ),
          );
          for (const [section, id] of [
            ["reports/branch_report", "report"],
            ["finance/payments", "finance"],
          ]) {
            await open(section + "?branch=1");
            const period = p.locator("#" + id + "-period-trigger");
            await period.press("Enter");
            await p.waitForSelector(
              "[data-period-trigger][aria-expanded=true]",
            );
            await p.keyboard.press("Escape");
            await p.waitForSelector("[data-period-trigger]:focus");
          }
        }
      }
      console.log(mode, width, colorScheme, "OK");
      await p.close();
    }
};
