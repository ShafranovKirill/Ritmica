import assert from "node:assert/strict";
import { chromium } from "playwright-core";

const browser = await chromium.launch({ channel: "chrome" });
try {
  const page = await browser.newPage({ baseURL: "http://localhost:4000" });
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  page.setDefaultTimeout(8000);
  await page.goto("/admin/sign-in");
  await page.locator("input[name=email]").fill(process.env.TEST_EMAIL);
  await page.locator("#work-password").fill(process.env.TEST_PASSWORD);
  await page.locator("#work-password").press("Enter");
  await page.locator("button[value=skip]").click();
  await page.waitForURL("**/admin/organizations/**");

  await page.goto(process.env.SEGMENTS);
  await page.locator(".phx-connected").first().waitFor();
  for (const width of [1440, 840, 390]) {
    await page.setViewportSize({ width, height: 800 });
    const opener = page.locator("#crm-edit-never");
    await opener.focus();
    await opener.press("Enter");
    await page.locator("#crm-card:modal #growth-segment").waitFor();
    assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).overflowY), "hidden");
    await page.keyboard.press("Escape");
    await page.locator("#crm-card:modal").waitFor({ state: "hidden" });
    await page.locator("#crm-edit-never:focus-visible").waitFor();
    assert.notEqual(await page.evaluate(() => getComputedStyle(document.documentElement).overflowY), "hidden");
    const row = page.locator("#crm-directory tbody tr").first();
    assert.equal(await row.evaluate(el => getComputedStyle(el).display), width === 1440 ? "table-row" : "grid");
    if (width < 1440) {
      const panel = page.locator(".work-card.crm-directory");
      assert.equal(await panel.evaluate(el => getComputedStyle(el).backgroundColor), "rgba(0, 0, 0, 0)");
      assert.equal(await panel.evaluate(el => getComputedStyle(el).boxShadow), "none");
    }
  }

  await page.locator("#crm-open-never").click();
  await page.locator("#crm-card [phx-click=enable]").click();
  const customer = page.locator("#crm-card").getByRole("link", { name: process.env.CUSTOMER });
  await customer.click();
  await page.locator("#customer-card:modal").waitFor();
  assert.equal(await page.locator("#customer-search").count(), 0);
  assert.ok(await page.locator("#crm-directory").isVisible());
  assert.ok(await page.locator("#crm-card").isVisible());
  await page.keyboard.press("Escape");
  await page.locator("#customer-card").waitFor({ state: "detached" });
  await customer.waitFor();

  for (const [url, width, field, amount] of [
    [process.env.CERTIFICATES, 390, "nominal", "2000"],
    [process.env.PASSES, 1440, "visits", "5"],
  ]) {
    await page.setViewportSize({ width, height: 800 });
    await page.goto(url);
    await page.locator(".phx-connected").first().waitFor();
    const create = page.locator("#finance-open-type");
    await create.focus();
    await create.press("Enter");
    const form = page.locator("#finance-sheet:modal #finance-type-form");
    const submit = form.locator('button[type="submit"]');
    await submit.click();
    await form.locator('[name="values[name]"]:invalid[aria-invalid=true]:focus').waitFor();
    await form.locator('[name="values[name]"]').fill("Подарок");
    await form.locator(`[name="values[${field}]"]`).fill(amount);
    assert.equal(await form.evaluate(el => new FormData(el).get("values[service]")), "");
    await submit.click();
    const table = page.locator("#benefit-types");
    await table.getByText("Подарок", { exact: true }).first().waitFor();
    await page.locator('[id^="finance-edit-type-"]').click();
    const toggle = form.locator('input[role=switch][name="values[branch_enabled]"]');
    assert.ok(await toggle.isChecked());
    await toggle.uncheck();
    await submit.click();
    await table.getByText("Выключен").waitFor();
    await page.reload();
    await page.locator(".phx-connected").first().waitFor();
    await table.getByText("Выключен").waitFor();
    assert.equal(await table.locator("[role=switch]").count(), 0);
  }
  assert.deepEqual(errors, []);
} finally {
  await browser.close();
}
