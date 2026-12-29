import assert from "node:assert/strict";
import {chromium} from "playwright-core";

const browser = await chromium.launch({channel: "chrome"});
try {
  const url = "http://localhost:4000";
  const page = await browser.newPage({baseURL: url});
  page.setDefaultTimeout(5000);
  const errors = [];
  page.on("pageerror", e => errors.push(e.message));
  const {COOKIE, SERVICES, SERVICE, LAYOUT} = process.env;
  await page.context().addCookies([{url, name: "_ritmica_work", value: COOKIE}]);
  const stacked = LAYOUT === "stacked";
  for (const width of [390, 1440]) {
    await page.setViewportSize({width, height: 900});
    for (const [query, key] of [["add_service=1", "new"], ["service=" + SERVICE, SERVICE],
      ["service=" + SERVICE + "&copy_service=1", "copy-" + SERVICE]]) {
      await page.goto(SERVICES + "?" + query);
      await page.locator(".phx-connected").first().waitFor();
      const form = page.locator("#editor-service-" + key);
      const root = form.locator(".service-editor");
      const name = root.locator("input[name=name]");
      await name.waitFor();
      if (key.startsWith("copy")) assert.match(await name.inputValue(), /копия/);
      const start = page.url();
      const button = part => root.locator('button[aria-controls$="-' + part + '"]');
      const draft = "Черновик " + key;
      await name.fill(draft);
      await root.locator('input[name=public_name][placeholder="' + draft + '"]').waitFor({state:"attached"});
      for (const theme of ["light", "dark"]) {
        await page.evaluate(t => document.documentElement.dataset.theme = t, theme);
        if (stacked) {
          await button("online").press("Enter");
          const region = root.locator('[role=region][id$="-online"]:focus-visible');
          await region.waitFor();
          assert.ok(await region.evaluate(el => parseFloat(getComputedStyle(el).outlineWidth) >= 2));
          await root.locator('button[aria-controls$="-online"][aria-current=location]').waitFor();
        } else {
          await button("main").press(width === 390 ? "ArrowRight" : "ArrowDown");
          await root.locator('[role=tab][aria-selected=true]:focus-visible').waitFor();
          assert.equal(await button("online").getAttribute("aria-selected"), "true");
          assert.ok(await button("online").evaluate(el => el.matches(":focus-visible") && parseFloat(getComputedStyle(el).outlineWidth) >= 2));
        }
        const prep = root.locator("textarea[name=preparation]");
        await prep.fill(theme);
        await root.locator('input[name=public_name][placeholder="' + draft + '"]').waitFor();
        assert.ok(await root.evaluate(el => el.scrollWidth <= el.clientWidth + 1), LAYOUT + width + key);
        await button("main").click();
        assert.equal(await name.inputValue(), draft);
        assert.equal(await prep.inputValue(), theme);
        assert.equal(page.url(), start);
      }
      await root.locator("input[name=price_min]").fill("abc");
      await button("extra").click();
      await form.locator('button[type=submit]').last().click();
      await root.locator('input[name=price_min][aria-invalid=true]:focus').waitFor();
      assert.match(await button("main").innerText(), /Проверьте поля/);
    }
  }
  assert.deepEqual(errors, []);
} finally {
  await browser.close();
}
