import assert from "node:assert/strict";

export async function checkMenu(button, target, label = /^Действия для .+/) {
  const page = button.page();
  assert.match(await button.getAttribute("aria-label"), label);
  const id = await button.getAttribute("popovertarget");
  assert.match(id, target);
  const theme = await page.locator("html").getAttribute("data-theme");
  for (const keyboard of [false, true]) {
    await page.evaluate(value => document.documentElement.dataset.theme = value, keyboard ? "dark" : "light");
    const geometry = await button.evaluate(el => {
      const svg = el.querySelector('svg[aria-hidden="true"]');
      const box = el.getBoundingClientRect();
      const icon = svg.getBoundingClientRect();
      const dots = svg.getBBox();
      return {
        centered: Math.abs(box.left + box.width / 2 - icon.left - 8) <= 1 &&
          Math.abs(box.top + box.height / 2 - icon.top - 8) <= 1 &&
          dots.width > 0 && dots.x + dots.width / 2 === 8 && dots.y + dots.height / 2 === 8,
        size: [icon.width, icon.height], text: el.textContent.trim()
      };
    });
    assert.deepEqual(geometry, {centered: true, size: [16, 16], text: ""}, id);
    if (keyboard) await button.press("Enter");
    else await button.click();
    const menu = page.locator("#" + id + ":popover-open");
    await menu.waitFor();
    if (await button.getAttribute("aria-expanded") !== null) assert.equal(await button.getAttribute("aria-expanded"), "true");
    if (keyboard) await page.keyboard.press("Tab");
    await page.keyboard.press("Escape");
    await menu.waitFor({state: "hidden"});
    assert(await button.evaluate(el => el === document.activeElement), id);
  }
  await page.evaluate(value => {
    if (value === null) delete document.documentElement.dataset.theme;
    else document.documentElement.dataset.theme = value;
  }, theme);
}
