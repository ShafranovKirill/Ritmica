import assert from "node:assert/strict";
import { chromium } from "playwright-core";

const browser = await chromium.launch({ channel: "chrome" });
try {
  const page = await browser.newPage({ baseURL: "http://localhost:4000" });
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  const uploads = [];
  page.on("response", response => {
    if (response.request().method() === "PUT") uploads.push({status: response.status()});
  });
  page.on("requestfailed", request => {
    if (request.method() === "PUT") uploads.push({error: request.failure()?.errorText});
  });
  page.setDefaultTimeout(8000);
  await page.goto("/panel/sign-in");
  await page.locator("input[name=email]").fill(process.env.TEST_EMAIL);
  await page.locator("#work-password").fill(process.env.TEST_PASSWORD);
  await page.locator("#work-password").press("Enter");
  await page.locator("button[value=skip]").click();
  await page.waitForURL("**/panel/companies/**");
  await page.goto(process.env.PROFILE);
  await page.locator(".phx-connected").first().waitFor();
  await page.locator("#staff-edit").click();
  const upload = page.locator("[phx-hook=PhotoUpload]");
  const dialog = upload.locator("[data-photo-crop]");
  const picker = upload.locator("[data-photo-file]");
  const trigger = upload.locator("[data-photo-select]");
  const canvas = upload.locator("[data-crop-preview]");
  for (const width of [1440, 390]) {
    await page.setViewportSize({width, height: 800});
    await trigger.focus();
    await picker.setInputFiles("scripts/demo_assets/sorella/team/01.webp");
    await dialog.locator("canvas:focus").waitFor();
    assert.ok(await dialog.evaluate(el => el.matches(":modal")));
    const bounds = await canvas.boundingBox();
    assert.ok(Math.abs(bounds.width - bounds.height) < 2);
    assert.ok(bounds.x >= 0 && bounds.x + bounds.width <= width);
    await page.keyboard.press("Tab");
    await page.keyboard.press("Shift+Tab");
    await dialog.locator("canvas:focus").waitFor();
    assert.equal(await canvas.evaluate(el => getComputedStyle(el).outlineStyle), "solid");
    const initial = await canvas.evaluate(el => el.toDataURL());
    await canvas.press("ArrowUp");
    assert.notEqual(await canvas.evaluate(el => el.toDataURL()), initial);
    const zoom = upload.locator("[data-crop-zoom]");
    await zoom.focus();
    await zoom.press("End");
    const zoomed = await canvas.evaluate(el => el.toDataURL());
    await upload.locator("[data-crop-rotate='90']").click();
    assert.notEqual(await canvas.evaluate(el => el.toDataURL()), zoomed);
    await upload.locator("[data-crop-reset]").click();
    assert.equal(await canvas.evaluate(el => el.toDataURL()), initial);
    await page.keyboard.press("Escape");
    await dialog.waitFor({state: "hidden"});
    assert.ok(await trigger.evaluate(el => document.activeElement === el));
    assert.ok(await page.locator("#staff-edit-dialog").evaluate(el => el.matches(":modal")));
  }
  await picker.setInputFiles({ name: "broken.txt", mimeType: "text/plain", buffer: Buffer.from("data") });
  await upload.locator("[data-photo-error]").waitFor();
  assert.ok(await upload.locator("[data-photo-error]").textContent());
  if (process.env.RITMICA_BROWSER_MEDIA === "1") {
    await picker.setInputFiles("scripts/demo_assets/sorella/team/01.webp");
    await dialog.locator("canvas:focus").waitFor();
    await upload.locator("[data-crop-rotate='90']").click();
    await upload.locator("[data-crop-apply]").click();
    try {
      await upload.locator("[data-photo-preview]").waitFor();
    } catch (error) {
      throw new Error(JSON.stringify({
        uploads, errors,
        message: await upload.locator("[data-photo-error]").textContent(),
        status: await upload.locator("[data-photo-status]").textContent()
      }) + "\n" + error.message);
    }
    assert.ok(await upload.locator("[data-photo-status]").textContent());
    await page.locator("#staff-edit-dialog button[type=submit]").first().click();
    await page.locator("#staff-edit-dialog").waitFor({state: "detached"});
    await page.getByRole("status").filter({hasText: "Фотография обрабатывается."}).waitFor();
  }
  assert.deepEqual(errors, []);
} finally {
  await browser.close();
}
