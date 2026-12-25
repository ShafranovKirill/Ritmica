import assert from "node:assert/strict";
import { chromium } from "playwright-core";

const browser = await chromium.launch({ channel: "chrome" });
try {
  const url = "http://localhost:4000";
  const page = await browser.newPage({ baseURL: url });
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  page.setDefaultTimeout(5000);
  await page.context().addCookies([{ url, name: "_ritmica_work", value: process.env.COOKIE }]);

  const branch = process.env.BRANCH_ID;
  await page.goto(process.env.LOCATION_SETTINGS);
  await page.locator(".phx-connected").first().waitFor();
  const edit = page.locator("#editor-branch-" + branch);
  await edit.getByRole("button", { name: "Адрес и время" }).click();
  await edit.locator("#branch-hours-" + branch + " summary").click();
  const closingTime = edit.locator("#branch-hours-rows-" + branch + "-1-to");
  const previous = await closingTime.inputValue();
  await closingTime.fill("08:00");
  await closingTime.evaluate(el => el.blur());
  await edit.getByRole("button", { name: "Основное" }).press("Enter");
  await edit.getByRole("button", { name: "Сохранить", exact: true }).press("Enter");
  await edit.locator("#branch-hours-rows-" + branch + "-1-to[aria-invalid=true]:focus").waitFor();
  await closingTime.fill(previous);
  await page.locator("#editor-branch-" + branch + ":not([data-dirty])").waitFor();
  await page.goto(process.env.LOCATIONS);

  const dialog = page.locator("#branch-create-dialog");
  const open = page.locator("#add_branch-trigger");
  const leave = page.locator("#location-leave");
  const discard = leave.getByRole("button", { name: "Перейти без сохранения", exact: true });
  const saveAndLeave = leave.getByRole("button", { name: "Сохранить и перейти", exact: true });
  for (const [width, height] of [[1440, 900], [390, 844]]) {
    await page.setViewportSize({ width, height });
    for (const theme of ["light", "dark"]) {
      await page.locator("html").evaluate((el, theme) => el.dataset.theme = theme, theme);
      await open.press("Enter");
      await dialog.waitFor();
      const name = dialog.locator("input[name=name]");
      const longName = "Локация" + "Длинноеназвание".repeat(10);
      await name.fill(longName);
      const save = dialog.getByRole("button", { name: "Создать локацию", exact: true });
      if (width === 1440 && theme === "light") {
        await page.keyboard.press("Escape");
        await saveAndLeave.click();
      } else {
        await save.press("Enter");
      }
      const address = dialog.locator("input[name=address][aria-invalid=true]:focus");
      await address.waitFor();
      assert.equal(await dialog.locator('[aria-controls="branch-location-new"]').getAttribute("aria-current"), "location");
      assert.equal(await name.inputValue(), longName);
      await address.fill("Проверочная улица, 12");
      await dialog.locator("#branch-hours-new summary").press("Enter");
      await dialog.locator("#branch-hours-rows-new-3-enabled").press("Space");
      await dialog.locator("#branch-hours-rows-new-3-from").waitFor({ state: "hidden" });
      assert(await dialog.locator("#branch-hours-rows-new-4-from").isVisible());

      const addSpace = dialog.locator("#add-space");
      await addSpace.press("Enter");
      const openFields = dialog.locator(".space-fields:not([hidden])");
      await openFields.locator("input[id^=name-]:focus").waitFor();
      await openFields.getByRole("combobox", { name: "Использование" }).press("Enter");
      await openFields.locator('[data-value=shared]').click();
      await save.press("Enter");
      await openFields.locator("input[id^=capacity-][aria-invalid=true]:focus").waitFor();
      assert.equal(await dialog.locator('[aria-controls="branch-spaces-new"]').getAttribute("aria-current"), "location");
      for (const key of ["Tab", "Shift+Tab"]) {
        await page.keyboard.press(key);
        assert(await dialog.evaluate(el => el.contains(document.activeElement)));
      }

      assert(await dialog.locator(".studio-create-dialog-body").evaluate(el => el.scrollWidth <= el.clientWidth + 1));
      await openFields.getByRole("button", { name: "Свернуть" }).press("Enter");
      await dialog.locator(".space-row:focus").press("Enter");
      await openFields.locator("input[id^=name-]:focus").waitFor();
      await openFields.getByRole("button", { name: "Отменить правки пространства" }).press("Enter");
      await dialog.locator("#add-space:focus").waitFor();
      await openFields.waitFor({ state: "detached" });
      assert.equal(await dialog.locator("input[name=address]").inputValue(), "Проверочная улица, 12");
      assert.equal(await name.inputValue(), longName);

      await page.keyboard.press("Escape");
      if (width === 390 && theme === "dark") {
        await saveAndLeave.click();
        await page.waitForURL(target =>
          target.searchParams.get("via") === "setup" &&
          target.searchParams.has("branch") &&
          target.searchParams.get("branch") !== branch &&
          !target.searchParams.has("add_branch")
        );
      } else {
        if (width === 1440 && theme === "light") {
          await leave.getByRole("button", { name: "Продолжить редактирование" }).click();
          await dialog.locator("#add-space:focus").waitFor();
          await page.keyboard.press("Escape");
        }
        await discard.press("Enter");
        await dialog.waitFor({ state: "detached" });
        await page.locator("#add_branch-trigger:focus").waitFor();
        const target = new URL(page.url());
        assert.equal(target.searchParams.get("via"), "setup");
        assert.equal(target.searchParams.get("branch"), branch);
      }
    }
  }
  const created = new URL(page.url()).searchParams.get("branch");
  const details = page.locator("#detail-branch-" + created);
  const listUrl = page.url();

  async function saveAfterBack(editor) {
    await editor.locator("[data-dirty]").waitFor();
    const position = await page.evaluate(() => navigation.currentEntry.index);
    await page.evaluate(() => history.back());
    await saveAndLeave.click();
    await page.waitForURL(listUrl);
    await details.waitFor({state: "detached"});
    assert.equal(await page.evaluate(() => navigation.currentEntry.index), position);
  }

  await page.locator("#edit-branch-" + created).click();
  await details.locator("input[name=name]").fill("Переименованная локация");
  await saveAfterBack(details);
  assert.equal(await page.locator("#open-branch-" + created).innerText(), "Переименованная локация");

  const spaces = page.locator("#spaces-trigger-" + created);
  await spaces.click();
  await details.locator("#add-space").click();
  await details.locator(".space-fields:not([hidden]) input[id^=name-]").fill("Кабинет");
  await saveAfterBack(details);
  assert.equal((await spaces.innerText()).trim(), "1 пространство");

  assert.deepEqual(errors, []);
} finally {
  await browser.close();
}
