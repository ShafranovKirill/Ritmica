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
  const list = edit.getByRole("tablist");
  for (const width of [390, 1440]) {
    await page.setViewportSize({width, height: 900});
    const vertical = width === 1440;
    await edit.locator(`[role=tablist][aria-orientation="${vertical ? "vertical" : "horizontal"}"]`).waitFor();
    const main = list.getByRole("tab", {name: "Основное"});
    const slug = edit.locator("#branch-main-" + branch + " input[name=path]");
    assert.ok(await slug.isVisible());
    assert.equal(await edit.locator(".form-save-bar").isVisible(), false);
    assert.equal(await edit.locator(".settings-sections .settings-section").count(), 3);
    assert.ok(await edit.locator(".settings-sections").evaluate(el => el.scrollWidth <= el.clientWidth));
    const row = edit.locator(".settings-row").first();
    const label = await row.locator("strong").boundingBox();
    const input = await row.locator("input").boundingBox();
    assert.ok(vertical ? input.x > label.x + label.width : input.y > label.y + label.height);
    assert.equal(await edit.locator("details input[name=path]").count(), 0);
    assert.equal(await list.locator("svg").count(), 0);
    for (const tab of await list.getByRole("tab").all()) {
      await tab.click();
      await page.mouse.move(0,0);
      if (vertical) {
        await page.setViewportSize({width, height: 480});
        await edit.evaluate(el => el.scrollIntoView({block: "start"}));
        await page.mouse.wheel(0, 130);
        await page.waitForFunction(el => el.getBoundingClientRect().top < 0, await edit.elementHandle());
      }
      await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
      assert.ok(await tab.evaluate(el => {
        const root = el.closest(".section-tabs");
        const path = root.querySelector(".section-tabs-outline path");
        const inverse = path.getScreenCTM().inverse();
        const inside = item => {
          const rect = item.getBoundingClientRect();
          return path.isPointInFill(new DOMPoint(rect.x + rect.width / 2, rect.y + rect.height / 2).matrixTransform(inverse));
        };
        return getComputedStyle(path).strokeWidth === "1px" &&
          inside(root.querySelector(".section-tabs-content")) &&
          [...el.parentElement.children].every(item => inside(item) === (el === item));
      }), "one outline encloses the panel and only the active tab");
    }
    await page.setViewportSize({width, height: 900});
    await main.click();
    await main.focus();
    await main.press(vertical ? "ArrowDown" : "ArrowRight");
    await list.locator('[aria-selected=true][aria-controls^=branch-location-]:focus').waitFor();
    assert.equal(await edit.getByRole("tabpanel").count(), 1);
    assert.ok(await edit.getByRole("tabpanel", {name: "Адрес и время"}).isVisible());
    assert.ok(await list.evaluate(el => el.scrollWidth <= el.clientWidth));
    await page.keyboard.press("Home");
    assert.equal(await main.getAttribute("aria-selected"), "true");
    assert.ok(await main.evaluate(el => el.matches(":focus-visible") && parseFloat(getComputedStyle(el).outlineWidth) >= 2));
  }
  const vk = edit.locator("input[name=vk_url]");
  await vk.fill("https://example.test/invalid");
  await vk.press("Enter");
  await edit.locator(".settings-control .failed").waitFor();
  assert.equal(await vk.getAttribute("aria-invalid"), "true");
  await vk.fill("https://vk.com/ritmica");
  await vk.press("Enter");
  await page.locator("[phx-click=undo-studio]").click();
  await page.waitForFunction(el => el.value === "", await vk.elementHandle());
  await vk.fill("https://vk.com/ritmica");
  await vk.press("Enter");
  await edit.locator(".settings-control .saved").first().waitFor();
  await page.reload();
  await page.locator(".phx-connected").first().waitFor();
  assert.equal(await vk.inputValue(), "https://vk.com/ritmica");
  const visibility = edit.locator(".settings-row [role=combobox]");
  await visibility.click();
  await edit.getByRole("option", {name: "Скрыта от клиентов"}).click();
  await edit.locator(".settings-control .saved").first().waitFor();
  await page.reload();
  await page.locator(".phx-connected").first().waitFor();
  assert.equal(await edit.locator("input[name=booking_visible]:checked").inputValue(), "false");
  await edit.getByRole("tab", { name: "Адрес и время" }).click();
  await edit.locator("#branch-hours-" + branch + " summary").click();
  const closingTime = edit.locator("#branch-hours-rows-" + branch + "-1-to");
  const previous = await closingTime.inputValue();
  await closingTime.fill("08:00");
  await closingTime.evaluate(el => el.blur());
  await edit.getByRole("tab", { name: "Основное" }).press("Enter");
  await vk.fill("https://vk.com/ritmica2");
  await vk.blur();
  await edit.locator(".settings-control .saved").first().waitFor();
  assert.ok(await edit.evaluate(el => el.hasAttribute("data-dirty")));
  await edit.getByRole("tab", { name: "Адрес и время" }).click();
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
