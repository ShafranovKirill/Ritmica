import { checkMenu } from "./action_menu.mjs";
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
  async function checkCloseButton(dialog) {
    const { outside, color, text } = await dialog.evaluate(el => {
      const close = el.querySelector(":scope > .ritmica-dialog-close");
      return {
        outside: close.getBoundingClientRect().left >= el.getBoundingClientRect().right,
        color: getComputedStyle(close, "::before").borderTopColor,
        text: getComputedStyle(el).color
      };
    });
    assert.equal(color, outside ? "rgb(255, 255, 255)" : text);
  }
  async function checkLayout(width) {
    const form = page.locator("#group-series-form");
    const sizes = await form.evaluate(el => {
      const grid = el.querySelector(".series-editor-columns");
      const body = el.closest(".wide-editor-body");
      const fields = [...el.querySelectorAll(".schedule-editor-dates input, .group-schedule-times input")];
      return {
        columns: getComputedStyle(grid).gridTemplateColumns.split(" ").length,
        overflow: [body, grid, ...grid.children, ...fields].filter(node =>
          node.scrollWidth > node.clientWidth + 1).map(node => node.id || node.className),
        borders: fields.map(node => getComputedStyle(node).borderColor),
        expected: getComputedStyle(el.querySelector(".work-filter-select-trigger")).borderColor
      };
    });
    assert.equal(sizes.columns, width <= 760 ? 1 : 2);
    assert.deepEqual(sizes.overflow, [], String(width) + "px");
    assert(sizes.borders.every(border => border === sizes.expected));
  }
  async function checkSeriesWidths(width) {
    for (const size of (width === 1440 ? [320, 768, 1024, width] : [width])) {
      await page.setViewportSize({ width: size, height: 840 });
      await checkLayout(size);
    }
  }
  const view = process.env.KIND === "group" ? "week" : "month";
  await page.goto(process.env.WORK_SCHEDULE + "?view=" + view);
  const grid = page.locator(".phx-connected #schedule-grid");
  await grid.locator(".work-schedule-person-total").first().waitFor();
  assert.equal(await grid.locator(".work-schedule-week").count(), view === "week" ? 1 : 0);
  for (const width of [390, 760, 761, 762, 763, 768, 1440]) {
    await page.setViewportSize({ width, height: 900 });
    await grid.evaluate(wrapper => {
      const heading = wrapper.querySelector(".work-schedule-total-heading");
      const cell = wrapper.querySelector(".work-schedule-person-total");
      const rem = parseFloat(getComputedStyle(document.documentElement).fontSize);
      const person = (innerWidth <= 760 ? 7 : 11.5) * rem;
      const total = (innerWidth <= 760 ? 3.75 : 5.25) * rem;
      for (const left of [0, wrapper.scrollWidth]) {
        wrapper.scrollLeft = left;
        const start = wrapper.getBoundingClientRect().left + wrapper.clientLeft + person;
        for (const element of [heading, cell]) {
          const rect = element.getBoundingClientRect();
          if (Math.abs(rect.left - start) > 1 || Math.abs(rect.width - total) > 1) {
            throw Error(`${innerWidth}px ${element.className}: ${rect.left}/${rect.width}, expected ${start}/${total}`);
          }
        }
      }
    });
  }

  for (const width of [1440, 390]) {
    await page.setViewportSize({ width, height: 840 });
    await page.goto(process.env.SETTINGS);
    await page.locator(".phx-connected").first().waitFor();
    if (width === 1440) {
      await page.evaluate(theme => document.documentElement.dataset.theme = theme, process.env.KIND === "group" ? "dark" : "light");
      await checkSettings(page);
    }
    await page.locator(".studio-settings-card").getByRole("link", { name: "Пространства", exact: true }).press("Enter");
    await page.locator("#add-space").waitFor();
    assert.equal(await page.locator(".branch-profile-fields").count(), 0);
    assert.equal(await page.locator(".space-card:visible").count(), process.env.KIND === "group" ? 2 : 0);
    if (process.env.KIND === "group") {
      await checkMenu(page.locator("[id^=space-menu-]").first(), /^actions-/);
      const rooms = page.locator(".space-row");
      const room = rooms.first();
      assert.match(await room.innerText(), /13\.02\.2035, 08:30 — 14\.02\.2035, 10:00/);
      const positions = await rooms.evaluateAll(rows => rows.map(row => {
        const rect = selector => row.querySelector(selector).getBoundingClientRect();
        return {
          dot: rect(".space-dot").left,
          title: rect("strong").left,
          detail: rect("small").left,
          overflow: row.scrollHeight > row.clientHeight + 1 || row.scrollWidth > row.clientWidth + 1
        };
      }));
      assert.deepEqual(positions[0], positions[1], String(width) + "px");
      assert.equal(positions[0].title, positions[0].detail);
      assert.equal(positions[0].overflow, false);
      await room.press("Enter");
      await page.locator(".space-fields input[id^=name-]:focus-visible").waitFor();
      assert(await page.locator(".space-settings").evaluate(el => el.scrollWidth <= el.clientWidth + 1));
      await page.getByRole("button", { name: "Свернуть", exact: true }).press("Enter");
      await page.locator(".space-row:focus-visible").waitFor();
    }
    await page.locator("#branch-settings-tabs a", { hasText: "Настройки локации" }).press("Enter");
    await page.locator(".branch-profile-fields").waitFor();
    assert.equal(await page.locator("#add-space").count(), 0);
    await page.goto(process.env.SCHEDULE_PATH);
    await page.locator(".phx-connected").first().waitFor();
    const card = page.locator(".schedule-click-row").first();
    await card.waitFor();
    const seriesSearch = page.locator("#group-search-input");
    const originalTheme = await page.locator("html").getAttribute("data-theme");
    for (const theme of ["light", "dark"]) {
      await page.locator("html").evaluate((el, theme) => el.dataset.theme = theme, theme);
      const borders = await page.locator("#group-search-input, #group-filter-trigger").evaluateAll(async fields => {
        for (const el of fields) getComputedStyle(el).borderColor;
        await Promise.all(fields.flatMap(el => el.getAnimations().map(anim => anim.finished)));
        return fields.map(el => {
          const css = getComputedStyle(el);
          return [css.borderColor, css.borderWidth, css.borderStyle, css.borderRadius];
        });
      });
      assert.equal(borders.length, 2);
      assert.deepEqual(borders[0], borders[1], theme + " " + width);
    }
    await page.locator("html").evaluate((el, theme) => {
      if (theme === null) delete el.dataset.theme;
      else el.dataset.theme = theme;
    }, originalTheme);
    const magnifier = page.locator("#group-search .ritmica-search-icon");
    await magnifier.waitFor();
    const icon = await magnifier.boundingBox();
    const field = await seriesSearch.boundingBox();
    assert(icon.x > field.x + field.width - 40 && icon.x + icon.width < field.x + field.width);
    assert(Math.abs(icon.y + icon.height / 2 - field.y - field.height / 2) < 1);
    await page.mouse.click(icon.x + icon.width / 2, icon.y + icon.height / 2);
    assert(await seriesSearch.evaluate(el => el === document.activeElement));
    const serviceName = await card.locator(".schedule-list-title").innerText();
    await seriesSearch.fill(serviceName);
    assert(await magnifier.isHidden());
    await page.waitForURL(url => url.searchParams.has("filters"));
    const listUrl = new URL(page.url());
    const table = await page.locator(".group-schedule-table").elementHandle();
    const seriesTitle = await page.locator("#group-title").innerText();
    async function checkOverlay(selector) {
      await page.locator(selector).waitFor();
      const current = new URL(page.url());
      assert.equal(current.pathname, listUrl.pathname);
      for (const key of ["day", "filters"]) {
        assert.equal(current.searchParams.get(key), listUrl.searchParams.get(key));
      }
      assert.equal(await seriesSearch.inputValue(), serviceName);
      assert(await table.evaluate(el => el.isConnected));
      assert.equal(await page.locator("#group-title").innerText(), seriesTitle);
      assert(await card.isVisible());
      assert.equal(await page.locator("dialog[open]").count(), 1);
    }
    const staffLink = card.locator(".schedule-staff a").first();
    await staffLink.click();
    await checkOverlay("#series-staff-card");
    assert.equal(await page.locator(".series-staff-week dt").count(), 7);
    await page.keyboard.press("Escape");
    await card.locator(".schedule-staff a:focus").waitFor();
    if (process.env.KIND === "personal") {
      await card.locator(".schedule-customer a").click();
      await checkOverlay("#customer-card");
      await page.locator("#customer-card-panel-tab-contacts").click();
      await page.locator("#customer-consent").waitFor();
      await checkOverlay("#customer-card");
      await page.keyboard.press("Escape");
      await card.locator(".schedule-customer a:focus").waitFor();
      await card.locator(".schedule-list-title").click();
      await page.locator(".schedule-date-state a").first().click();
      await checkOverlay("#customer-card");
      await page.locator("#customer-card .panel-back-arrow").click();
      await checkOverlay("#group-schedule-dialog");
      await page.keyboard.press("Escape");
      await card.locator(".schedule-list-title:focus").waitFor();
    }
    await card.locator(".schedule-list-title").click();
    await page.locator(".schedule-date-link").last().click();
    await page.locator("#schedule-session-drawer [id^=client-open-]").first().click();
    await checkOverlay("#customer-card");
    await page.locator("#customer-card .panel-back-arrow").click();
    await checkOverlay("#schedule-session-drawer");
    await page.keyboard.press("Escape");
    await page.locator(".schedule-date-link:focus").waitFor();
    await page.keyboard.press("Escape");
    await card.locator(".schedule-list-title:focus").waitFor();
    const trigger = page.locator("#group-filter-trigger");
    const star = page.locator("#branch-panel-star");
    await seriesSearch.waitFor();
    assert.equal(await trigger.innerText(), "");
    assert.equal(await page.locator(".group-list-filters").evaluate(el => el.scrollWidth <= el.clientWidth + 1), true);
    const starStyle = () => star.evaluate(el => {
      const css = getComputedStyle(el);
      return [css.backgroundColor, css.boxShadow, css.borderTopWidth, css.color];
    });
    const plain = ["rgba(0, 0, 0, 0)", "none", "0px"];
    const size = await star.boundingBox();
    for (const [reducedMotion, duration] of [["reduce", "0s"], ["no-preference", "0.12s"]]) {
      await page.emulateMedia({reducedMotion});
      assert.equal(await star.evaluate(el => getComputedStyle(el).transitionDuration), duration);
      assert.deepEqual(await star.boundingBox(), size);
      assert.deepEqual((await starStyle()).slice(0, 3), plain);
    }
    await page.emulateMedia({reducedMotion: null});
    const idle = await starStyle();
    assert.deepEqual(idle.slice(0, 3), plain);
    await star.hover();
    await star.evaluate(el => Promise.all(el.getAnimations().map(anim => anim.finished)));
    const hover = await starStyle();
    assert.deepEqual(hover.slice(0, 3), plain);
    assert.notEqual(hover[3], idle[3]);
    await seriesSearch.fill("Нет совпадения");
    await card.waitFor({state: "detached"});
    await seriesSearch.fill("");
    await magnifier.waitFor();
    await card.waitFor();
    await seriesSearch.press("Tab");
    await page.locator("#group-filter-trigger:focus-visible").waitFor();
    await trigger.press("Enter");
    await page.locator("#group-schedule-filters:popover-open").waitFor();
    await page.keyboard.press("Tab");
    await page.locator("#group-filter-trainer [role=combobox]:focus-visible").waitFor();
    await page.keyboard.press("Escape");
    await page.locator("#group-filter-trigger:focus").waitFor();
    assert.equal(await card.locator(".table-action").count(), 4);
    await card.locator(".table-action").last().hover();
    assert(await card.evaluate(el => el.matches(":hover") &&
      [...el.cells].every(c => getComputedStyle(c).backgroundColor === "rgba(0, 0, 0, 0)")));
    assert.equal(await page.locator("#group-create").innerText(), "Создать серию");
    await page.locator("#group-create").click();
    await page.locator("#group-period-end").waitFor();
    assert.equal(await page.getByRole("button", { name: "Еженедельно" }).count(), 0);
    await page.getByText("Занятий: 4", { exact: true }).waitFor();
    if (process.env.KIND === "group") {
      const space = page.locator("#group-space-1");
      assert.equal(await space.locator("[role=option]").count(), 2);
      assert.equal((await space.locator("[aria-selected=true]").innerText()).trim(), "Основной зал");
      const trigger = space.locator("[role=combobox]");
      await trigger.press("ArrowDown");
      await space.getByRole("option", {name: "Йога"}).click();
      await space.locator("[aria-selected=true]", {hasText: "Йога"}).waitFor({state: "attached"});
      await trigger.press("ArrowDown");
      await page.keyboard.press("Escape");
      await space.locator("[role=combobox]:focus").waitFor();
    } else {
      assert.equal(await page.locator("#group-space-1, #group-filter-space, .schedule-room").count(), 0);
    }
    await checkCloseButton(page.locator("#group-schedule-dialog"));
    await page.mouse.move(0, 0);
    await checkSeriesWidths(width);
    assert.equal(await page.locator(".series-weekday input:visible:enabled").count(), 7);
    assert.equal(await page.locator(".series-weekday input:checked").count(), 1);
    const second = page.locator(".series-weekday input:not(:checked)").first();
    await second.press("Space");
    await page.getByText("Занятий: 7", { exact: true }).waitFor();
    assert.equal(await page.locator(".series-weekday input:checked").count(), 2);
    assert.equal(await page.locator("#group-start-2, [phx-click=copy-day], [phx-click=add-row]").count(), 0);
    const people = page.locator("#group-schedule-options .schedule-editor-people");
    assert(!await people.isVisible());
    await page.locator("#group-schedule-options .work-disclosure-trigger").press("Enter");
    await people.waitFor();
    const options = page.locator("#group-schedule-options");
    const labels = await options.locator(".work-field > span:first-child, .group-schedule-extension > span")
      .evaluateAll(nodes => nodes.map(node => {
        const { fontSize, fontWeight, lineHeight } = getComputedStyle(node);
        return [fontSize, fontWeight, lineHeight];
      }));
    assert.equal(labels.length, 3);
    assert.deepEqual(labels[0], labels[1]);
    assert.deepEqual(labels[0], labels[2]);
    assert.equal(await options.locator("[phx-click=customer-search]").count(), 0);
    const search = options.locator("#series-customer-query");
    await page.keyboard.press("Tab");
    await search.and(page.locator(":focus-visible")).waitFor();
    const lookupIcon = options.locator(".ritmica-search-icon");
    await lookupIcon.waitFor();
    await search.fill("Проверка поиска");
    assert(await lookupIcon.isHidden());
    await options.locator("#series-customer-results-create").waitFor();
    await search.fill("");
    await lookupIcon.waitFor();
    await page.keyboard.press("Tab");
    await options.locator("#group-schedule-comment:focus").waitFor();
    await page.keyboard.press("Tab");
    const extension = options.locator("input[type=checkbox][name=allow_extension]");
    await options.locator("[name=allow_extension]:focus-visible").waitFor();
    await extension.press("Space");
    assert(await extension.isChecked());
    await extension.press("Space");
    await checkLayout(width);
    await page.locator("#group-start-1").focus();
    await page.locator("#group-series-form .group-schedule-footer .work-primary").click();
    await page.locator("#group-schedule-error:focus").waitFor();
    assert(await page.locator("#group-schedule-error").evaluate(el =>
      el.getBoundingClientRect().bottom <= el.closest("form").querySelector(".group-schedule-footer").getBoundingClientRect().top));
    await page.keyboard.press("Escape");
    await page.getByRole("button", { name: "Выйти без сохранения", exact: true }).click();
    await page.locator("#group-create:focus").waitFor();
    await card.locator(".schedule-list-title").press("Enter");
    await page.locator("#group-series-tab-settings").press("Enter");
    await page.locator("#schedule-edit-scope").waitFor();
    assert.equal(await page.locator(".series-weekday input:visible:enabled").count(), 7);
    await page.getByText("Занятий: 1", { exact: true }).waitFor();
    await checkCloseButton(page.locator("#group-series-edit-dialog"));
    await page.mouse.move(0, 0);
    await checkSeriesWidths(width);
    assert.equal(await page.locator("#group-start-1").inputValue(), "10:00");
    assert.equal(await page.locator("#group-start-2").count(), 0);
    await page.locator("#group-series-form").getByRole("button", { name: "Сохранить", exact: true }).waitFor();
    const check = page.locator("[phx-click=check-schedule]");
    await check.click();
    await check.getByText("Конфликтов нет").waitFor();
    await page.locator("#group-start-1").fill("12:00");
    await check.getByText("Проверить расписание").waitFor();
    await check.click();
    await page.locator(".series-conflict", { hasText: "Исполнитель занят" }).waitFor();
    await page.locator("#schedule-check-results:focus").waitFor();
    assert(await page.locator(".series-conflict").evaluate(el =>
      el.getBoundingClientRect().bottom <= el.closest("form").querySelector(".group-schedule-footer").getBoundingClientRect().top));
    await page.keyboard.press("Escape");
    await page.getByRole("button", { name: "Выйти без сохранения", exact: true }).click();
    await page.locator("#group-series-tab-settings:focus").waitFor();
    await page.locator(".schedule-date-link").last().press("Enter");
    await page.locator("#schedule-edit-date").waitFor();
    await checkCloseButton(page.locator("#schedule-session-drawer"));
    await page.locator("#schedule-edit-date").press("Enter");
    const editor = page.locator("#schedule-session-drawer.schedule-session-editor");
    await editor.waitFor();
    await checkCloseButton(editor);
    assert.equal(await editor.locator("input[name=time]").inputValue(), "12:00");
    assert(await editor.locator(".wide-editor-body").evaluate(el => el.scrollWidth <= el.clientWidth + 1));
    await page.keyboard.press("Tab");
    await editor.locator(":focus-visible").first().waitFor();
    await editor.locator("input[name=end_time]").fill("11:45");
    await editor.locator(".schedule-session-footer button").click();
    await editor.locator("[role=alert]").first().waitFor();
    await editor.locator("input[name=end_time]").fill("12:30");
    await editor.locator(".schedule-session-footer button").click();
    await page.getByText("Расписание занятия обновлено.").waitFor();
    await page.keyboard.press("Escape");
    await page.locator("#schedule-edit-date:focus").waitFor();
    await page.keyboard.press("Escape");
    await page.locator(".schedule-date-link:focus").waitFor();
  }
  assert.deepEqual(errors, []);
} finally {
  await browser.close();
}

async function checkSettings(page) {
  const rail = page.locator("[data-journal-rail]:visible").first();
  const link = page.locator('.work-sidebar-nav a[aria-label="Настройки"]');
  async function checkIcon(size) {
    const icon = link.locator("svg");
    const box = await icon.boundingBox();
    const item = await link.boundingBox();
    assert(Math.abs(box.width - size) < 0.1 && Math.abs(box.height - size) < 0.1);
    assert(Math.abs(box.y + box.height / 2 - item.y - item.height / 2) <= 1);
  }
  for (const width of [1440, 768, 390]) {
    await page.setViewportSize({width, height: 900});
    if (width === 390 || await page.locator(".journal-rail-compact").count()) await rail.click();
    await page.locator(width === 390 ? ".work-shell.sidebar-expanded" : ".work-shell:not(.journal-rail-compact)").waitFor();
    await link.scrollIntoViewIfNeeded();
    await checkIcon(18.975);
    if (width === 390) {
      await page.keyboard.press("Escape");
      continue;
    }
    await rail.click();
    await page.locator(".work-shell.journal-rail-compact").waitFor();
    await link.hover();
    await link.locator(".work-nav-label:popover-open").filter({hasText: "Настройки"}).waitFor();
    await checkIcon(17.25);
    await rail.click();
  }
  await page.setViewportSize({width: 1440, height: 840});
}
