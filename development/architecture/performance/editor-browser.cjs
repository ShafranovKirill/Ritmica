// Run with an authenticated Playwright page on the local demo.
// The fixture is the same as navigation-browser.json. No valid form is submitted.
const assert = require("node:assert/strict");

module.exports = async function checkEditors(page) {
  const base = "http://127.0.0.1:4000/admin/organizations/3/";
  const prompt = page.locator(".work-alert-popup");
  const open = async path => {
    await page.goto(base + path);
    await page.waitForSelector(".phx-connected");
  };

  await open("network/team");
  await page.locator("#add_performer-trigger").press("Enter");
  const name = page.locator("#editor-performer-new input[name=name]");
  await name.fill("Проверка");
  await name.press("Escape");
  await prompt.waitFor();
  assert.equal(await prompt.count(), 1);
  await prompt.locator(".work-outline").press("Enter");
  await page.waitForSelector("#editor-performer-new input[name=name]:focus");
  assert.equal(await name.inputValue(), "Проверка");
  await name.fill("");
  await name.press("Escape");
  await page.waitForSelector("#add_performer-trigger:focus");
  assert.equal(await prompt.count(), 0);

  await page.locator("#add_performer-trigger").press("Enter");
  await name.fill("Проверка");
  await page.goBack();
  await prompt.locator(".work-primary").press("Enter");
  await name.waitFor({state:"detached"});
  assert.equal(await prompt.count(), 0);

  await open("branches/1/journal?day=2026-12-17&view=list");
  await page.locator("#journal-event-61").press("Enter");
  await page.locator("#visit-sheet .work-visit-tabs a[href*='notes']").press("Enter");
  const note = page.locator(".entity-notes textarea[name=body]");
  await note.fill("   ");
  await page.locator(".entity-notes form button").first().press("Enter");
  await page.waitForSelector(".entity-notes textarea[aria-invalid=true][aria-describedby]:focus");
  await note.fill("Проверка");
  await note.press("Escape");
  await prompt.locator(".work-primary").press("Enter");
  await page.waitForSelector("#journal-event-61:focus");
  assert.equal(await prompt.count(), 0);
};
