import assert from "node:assert/strict";
import {chromium} from "playwright-core";
import {resolve, sep} from "node:path";

const borderColor = dark => dark ? "rgb(64, 64, 71)" : "rgb(222, 222, 227)";
const browser = await chromium.launch({channel: "chrome"});
try {
  const page = await browser.newPage();
  page.setDefaultTimeout(5000);
  const root = resolve("priv/static");
  const errors = [];
  page.on("pageerror", e => errors.push(e.message));
  // Serve real CSS imports from the checkout, without opening a second web instance.
  await page.route("**/*", route => {
    const {pathname} = new URL(route.request().url());
    const path = resolve(root, "." + pathname);
    if (pathname === "/workplace/inbox.svg") return route.fulfill({path, contentType:"image/svg+xml"});
    if (path.startsWith(root + sep) && path.endsWith(".css"))
      return route.fulfill({path, contentType:"text/css"});
    if (pathname === "/vendor/staff-description.js" || pathname === "/workplace/section-tabs.js")
      return route.fulfill({path, contentType:"text/javascript"});
    if (pathname === "/booking") return route.fulfill({contentType:"text/html", body:
      '<!doctype html><meta charset="utf-8"><link rel="stylesheet" href="/workplace/filter-bar.css">' +
      ["loading", "dialog-close", "search", "empty-state", "text-links"].map(name => `<link rel="stylesheet" href="/workplace/${name}.css">`).join("") +
      '<link rel="stylesheet" href="/public-booking.css"><link rel="stylesheet" href="/booking-embed.css"><body class="booking-body"><main class="booking-page">' +
      '<label class="booking-field">Имя<input></label><div class="catalog-filters"></div>' +
      '<button class="booking-button">Записаться</button></main><div data-ritmica-booking data-ritmica-panel><button>Открыть</button></div>'});
    if (pathname !== "/") return route.abort();
    return route.fulfill({contentType:"text/html", body:
      '<!doctype html><meta charset="utf-8"><link rel="stylesheet" href="/workplace.css">' +
      '<link rel="stylesheet" href="/staff_profile.css"><link rel="stylesheet" href="/work_schedule.css"><link rel="stylesheet" href="/public-booking.css">' + process.env.UI_FIXTURE});
  });
  page.on("response", r => { if (!r.ok()) errors.push(r.url()); });
  for (const width of [390,768,1280,1440,1920]) {
    await page.setViewportSize({width,height:900});
    await page.goto("http://fixture.test/");
    await page.evaluate(async () => {
      const {sectionTabs} = await import("/workplace/section-tabs.js");
      for (const el of document.querySelectorAll(".section-tabs")) sectionTabs.mounted.call({el});
    });
    await page.locator("#first-a-tab").press("End");
    await page.locator("#second-b").dispatchEvent("ritmica:reveal-error", {bubbles:true});
    await page.locator("#second-a-tab").click();
    assert.ok(await page.locator("#first-b").isVisible());
    assert.ok(await page.locator("#second-a").isVisible());
    const mount = () => page.evaluate(async () => {
      const {StaffDescription} = await import("/vendor/staff-description.js");
      window.editor?.destroyed();
      window.editor = {...StaffDescription, el:document.querySelector("#description")};
      window.editor.mounted();
    });
    await mount();
    await page.locator(".tiptap").fill("Описание услуги");
    await page.waitForFunction(() => document.querySelector("[name=description]").value.includes("Описание услуги"));
    await mount();
    await page.locator(".tiptap").getByText("Описание услуги").waitFor();
    await page.evaluate(async () => {
      const {mountServicePhoto} = await import("/vendor/staff-description.js");
      mountServicePhoto(document.querySelector("#photo"));
    });
    const choose = page.getByRole("button", {name:"Выбрать фото"});
    await choose.waitFor();
    await page.locator("#photo input[type=file]").setInputFiles({
      name:"invalid.txt", mimeType:"text/plain", buffer:Buffer.from("invalid")
    });
    await page.getByText("Ошибка формата").waitFor();
    const select = await page.locator("#field-location").evaluate(e => e.outerHTML);
    for (const theme of ["light","dark"]) {
      const result = await page.evaluate(async theme => {
        document.documentElement.dataset.theme = theme;
        await Promise.all(document.getAnimations().filter(a => a instanceof CSSTransition).map(a => a.finished));
        const css = selector => getComputedStyle(document.querySelector(selector));
        const shape = selector => {
          const s = css(selector);
          return [s.borderRadius,s.borderWidth,s.borderStyle,s.borderColor,s.minHeight,s.backgroundColor, selector === "textarea" ? null : document.querySelector(selector).getBoundingClientRect().height];
        };
        const standard = ["[name=name]","[name=query]","textarea","#field-location [role=combobox]",
          "#link","#checkout-url-fixture",".finance-checkout button[data-copy-field]",".finance-checkout a","#photo button"];
        const compact = ["[name=filter]","#field-sort [role=combobox]",".work-filter-row-compact .work-button"];
        const typography = selector => {
          const s = css(selector);
          return [s.fontSize, s.fontWeight];
        };
        return {
          labels: [".work-field:has([name=name]) > span:first-child", "#field-location-label",
            ".work-field:has([name=duration]) > span:first-child"].map(typography),
          errors: [".ritmica-field-error", "#field-missing-error"].map(typography),
          shell: [css("#unit-fixture").maxWidth, css("#unit-fixture").rowGap, css(".work-primary").fontWeight],
          switches: [...document.querySelectorAll('[role=switch]')].map(e => {
            const s = getComputedStyle(e);
            return [s.width,s.height,s.border,s.borderRadius,s.appearance,getComputedStyle(e,"::after").width];
          }),
          toolbar: shape(".tiptap-button"),
          dense: ["[name=compact]","#field-room [role=combobox]",".schedule-editor-grid .work-button"].map(shape),
          fields: standard.map(shape), filters: compact.map(shape), primary: shape(".work-primary"),
          error: css("[name=invalid]").borderColor, selectError: css("#field-missing [role=combobox]").borderColor,
          disabled: css("#disabled").opacity, overflow: document.documentElement.scrollWidth > innerWidth
        };
      }, theme);
      const label = theme + " " + width;
      for (const field of result.labels) assert.deepEqual(field, ["12.9px", "650"], label);
      for (const error of result.errors) assert.deepEqual(error, ["12.9px", "400"], label);
      assert.deepEqual(result.shell, ["1650px", "17.25px", "580"], label);
      const menus = await page.evaluate(() => {
        const menu = document.createElement("div");
        menu.popover = "manual";
        document.body.append(menu);
        menu.showPopover();
        const shadows = ["work-account-menu", "work-filter-select-list", "journal-action-menu"].map(cls => {
          menu.className = cls;
          return getComputedStyle(menu).boxShadow;
        });
        menu.remove();
        return shadows;
      });
      for (const shadow of menus)
        assert.equal(shadow, `rgba(0, 0, 0, ${theme === "dark" ? 0.32 : 0.14}) 0px 6px 24px 0px`, label);
      for (const reducedMotion of ["no-preference", "reduce"]) {
        await page.emulateMedia({reducedMotion});
        const backdrops = await page.locator("#workplace > dialog").evaluateAll(dialogs =>
          dialogs.map(dialog => {
            dialog.showModal();
            const color = getComputedStyle(dialog, "::backdrop").backgroundColor;
            const shadow = getComputedStyle(dialog).boxShadow;
            const count = document.querySelectorAll("dialog:modal").length;
            dialog.close();
            return [dialog.id, color, shadow, count];
          }));
        assert.equal(backdrops.length, 6);
        for (const [id, color, shadow, count] of backdrops) {
          assert.equal(count, 1, id);
          assert.equal(shadow, `rgba(0, 0, 0, ${theme === "dark" ? 0.48 : 0.24}) 0px 20px 90px 0px`, id);
          assert.equal(color, theme === "dark" ? "rgba(0, 0, 0, 0.64)" : "rgba(0, 0, 0, 0.48)",
            [label, reducedMotion, id].join(" "));
        }
      }
      const empty = page.locator(".work-empty");
      const icon = await empty.evaluate(el => {
        const style = getComputedStyle(el, "::before");
        return [style.maskImage, style.width, style.height];
      });
      assert.match(icon[0], /workplace\/inbox\.svg/);
      assert.deepEqual(icon.slice(1), ["28px", "28px"]);
      assert.equal(await empty.locator("[role=status]").innerText(), "Ничего не найдено");
      assert.equal(await empty.locator("a[data-phx-link=patch]").getAttribute("href"), "/panel?branch=7");
      assert.equal(await page.locator(".work-alert-error[role=alert]").count(), 1);
      const leave = page.locator("#notify-rule-leave");
      await leave.evaluate(el => el.showModal());
      await page.keyboard.press("Tab");
      assert.ok(await leave.locator("[data-discard]").evaluate(el =>
        el.matches(":focus-visible") && parseFloat(getComputedStyle(el).outlineWidth) >= 2));
      assert.ok(await leave.evaluate(el => el.scrollWidth <= el.clientWidth));
      await page.keyboard.press("Escape");
      await leave.waitFor({state:"hidden"});
      const form = page.locator("#action-fixture");
      assert.deepEqual(await form.evaluate(f => Object.fromEntries(new FormData(f))),
        {"entry[time]":"09:30",mode:"one"});
      assert.ok(await form.getByLabel("Адрес").evaluate(e => e.readOnly && !e.name));
      assert.ok(await form.getByLabel("Начало").evaluate(e =>
        e.required && e.labels.length === 1 && e.getAttribute("aria-invalid") === "true" &&
        e.getAttribute("aria-describedby") === "time-hint action-time-error" &&
        document.querySelectorAll("#action-time-error").length === 1));
      await form.evaluate(f => {
        f.dataset.submits = "0";
        f.onsubmit = e => { e.preventDefault(); f.dataset.submits++; };
      });
      await form.locator("#cancel-action").press("Enter");
      await page.keyboard.press("Tab");
      assert.ok(await form.getByRole("button",{name:"Добавить"}).evaluate(e =>
        e.matches(":focus-visible") && parseFloat(getComputedStyle(e).outlineWidth) >= 2));
      assert.equal(await form.getAttribute("data-submits"), "0");
      const save = form.locator(".work-danger");
      assert.ok(await save.getAttribute("phx-disable-with"));
      await save.press("Enter");
      assert.equal(await form.getAttribute("data-submits"), "1");
      const units = page.locator("#unit-fixture .work-unit");
      assert.deepEqual(await units.allTextContents(), ["₽", "мин", "шт."]);
      assert.deepEqual(await page.locator("#unit-fixture").evaluate(form => Object.fromEntries(new FormData(form))),
        {amount:"1250,50", duration:"15", capacity:"0"});
      for (const unit of await units.all()) {
        assert.ok(await unit.evaluate(el => {
          const field = el.previousElementSibling;
          const a = field.getBoundingClientRect(), b = el.getBoundingClientRect();
          return Math.abs(a.right - b.left) < 1 && a.height === b.height &&
            getComputedStyle(field).borderTopRightRadius === "0px" &&
            getComputedStyle(el).borderTopRightRadius === "8px" &&
            getComputedStyle(el).borderTopColor === getComputedStyle(field).borderTopColor;
        }), label);
        await unit.click();
        assert.ok(await unit.evaluate(el => el.previousElementSibling === document.activeElement));
      }
      assert.equal(result.switches.length,3);
      for (const item of result.switches) assert.deepEqual(item,result.switches[0]);
      assert.equal(result.switches[0][4],"none");
      assert.deepEqual(result.toolbar.slice(0,5),result.dense[0].slice(0,5));
      const toggle = page.locator(".service-toggle [role=switch]");
      await toggle.focus();
      await page.keyboard.press("Space");
      assert.ok(await toggle.isChecked());
      assert.ok(await toggle.evaluate(e => getComputedStyle(e,"::after").transform !== "none" &&
        parseFloat(getComputedStyle(e).outlineWidth) >= 2));
      await page.keyboard.press("Space");
      for (const group of [result.fields,result.filters,result.dense])
        for (const item of group) {
          assert.deepEqual(item.slice(0,6), group[0].slice(0,6), label + JSON.stringify(group));
          if (item[6]) assert.ok(Math.abs(item[6] - group[0][6]) < 1, label + JSON.stringify(group));
        }
      for (const group of [result.fields,result.filters,result.dense])
        assert.deepEqual(group[0].slice(0,4),["8px","1px","solid",borderColor(theme === "dark")],label);
      assert.equal(result.primary[0],result.fields[0][0]);
      assert.equal(result.primary[4],result.fields[0][4]);
      assert.notEqual(result.error,result.fields[0][3]);
      assert.equal(result.error,result.selectError);
      assert.ok(Number(result.disabled) < 1);
      assert.equal(result.overflow,false);
      const focusStyles = [];
      for (const selector of ["[name=query]", "#field-location [role=combobox]", "#checkout-url-fixture",
        ".finance-checkout button[data-copy-field]", ".finance-checkout a", ".service-toggle [role=switch]"]) {
        const control = page.locator(selector);
        await control.focus();
        focusStyles.push(await control.evaluate(e => {
          const s = getComputedStyle(e);
          return [s.outlineStyle,s.outlineWidth,s.outlineColor,s.outlineOffset];
        }));
      }
      for (const style of focusStyles) assert.deepEqual(style,focusStyles[0],label + JSON.stringify(focusStyles));
      await choose.focus();
      await page.evaluate(async () => {
        const {showConfirmation} = await import("/vendor/staff-description.js");
        window.confirmed = showConfirmation({title:"Проверка",cancel:"Отмена",action:"Применить"});
      });
      const cancel = page.getByRole("button", {name:"Отмена"});
      await cancel.waitFor();
      await page.waitForFunction(() => document.activeElement.closest(".work-alert-actions"));
      assert.deepEqual(await cancel.evaluate(e => {
        const s = getComputedStyle(e);
        return [s.borderRadius,s.borderWidth,s.borderStyle,s.borderColor,s.minHeight,s.backgroundColor];
      }),result.fields[0].slice(0,6));
      await page.keyboard.press("Escape");
      await cancel.waitFor({state:"detached"});
      assert.equal(await page.evaluate(() => window.confirmed),false);
      assert.ok(await choose.evaluate(e => e === document.activeElement));
      await page.locator("[name=name]").focus();
      await page.keyboard.press("Tab");
      assert.ok(await page.locator("[name=query]").evaluate(e =>
        e.matches(":focus-visible") && parseFloat(getComputedStyle(e).outlineWidth) >= 2));
    }
    await page.goto("http://fixture.test/booking");
    await page.locator(".catalog-filters").evaluate((e, html) => { e.innerHTML = html; }, select);
    for (const dark of [false,true]) {
      const [input, dropdown, button, embed] = await page.evaluate(dark => {
        document.body.classList.toggle("booking-dark",dark);
        document.querySelector("[data-ritmica-panel]").dataset.ritmicaTheme = dark ? "dark" : "light";
        return [".booking-field input","[role=combobox]",".booking-button","[data-ritmica-booking] > button"].map(selector => {
          const s = getComputedStyle(document.querySelector(selector));
          return [s.borderRadius, s.borderStyle, s.borderWidth, s.minHeight, s.borderColor];
        });
      },dark);
      assert.deepEqual(input,["8px","solid","1px","44px",borderColor(dark)]);
      assert.deepEqual(input,dropdown);
      assert.deepEqual(input,button);
      assert.deepEqual(input,embed);
    }
  }
  assert.deepEqual(errors,[]);
} finally {
  await browser.close();
}
