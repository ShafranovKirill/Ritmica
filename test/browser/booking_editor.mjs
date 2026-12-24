import assert from "node:assert/strict";
import {chromium} from "playwright-core";

const browser = await chromium.launch({channel: "chrome"});
const url = "http://localhost:4000";
const page = await browser.newPage({baseURL: url});
page.setDefaultTimeout(6000);
const errors = [];
page.on("pageerror", e => errors.push(e.message));
page.on("request", r => {
  if (r.method() !== "GET" && r.url().includes("booking-preview")) errors.push(r.url());
});
await page.context().addCookies([{url, name: "_ritmica_work", value: process.env.COOKIE}]);
const frame = page.frameLocator("#publication-live-preview iframe");
const stage = frame.locator("[data-booking-stage]");
const button = name => stage.getByRole("button", {name, exact: true});
const trigger = page.locator("#location-preview-trigger");
const preview = page.locator("dialog#publication-live-preview[open]");
async function openPreview() {
  await trigger.press("Enter");
  await preview.locator("[data-group-close]:focus").waitFor();
  await button("Записаться · Pilates").waitFor();
}
async function closePreview() {
  await preview.locator("[data-group-close]").click();
  await page.locator("#location-preview-trigger:focus").waitFor();
  assert.equal(await page.locator("#publication-live-preview iframe").count(), 0);
}
try {
  await page.goto(process.env.EDITOR);
  await page.locator(".phx-connected [data-cover-new]").waitFor();
  assert.equal(await page.locator("#publication-new-form, .publication-section-tabs a[href*='tab=scenario']").count(),0);
  assert.equal(await page.locator("#publication-live-preview iframe").count(), 0);
  assert.equal(await page.locator('[name="settings[performers]"]').count() > 0, process.argv[2] === "pro");
  for (const width of [320,390,768,1440]) {
    await page.setViewportSize({width,height:900});
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "overflow " + width);
    await page.locator('[phx-click=page-colors][value=reset]').scrollIntoViewIfNeeded();
    const before = await page.evaluate(() => scrollY);
    await openPreview();
    assert(await preview.evaluate(el => el.scrollWidth <= el.clientWidth), "preview overflow " + width);
    await page.keyboard.press("Escape");
    await page.locator("#location-preview-trigger:focus-visible").waitFor();
    assert.equal(await page.evaluate(() => scrollY), before, "preview scroll " + width);
  }
  await openPreview();
  const language = frame.locator("[data-booking-language] [role=combobox]");
  const bilingual = process.argv[2] === "pro";
  assert.equal(await language.count(), bilingual ? 1 : 0);
  assert.equal(await page.locator("#booking-languages").count(), 0);
  await page.locator('[phx-click=device][value=phone][aria-pressed=true]').waitFor();
  await page.locator('[phx-click=device][value=desktop]').click();
  await preview.locator('[value=desktop][aria-pressed=true]').waitFor();
  assert(await preview.locator("iframe").evaluate(el => el.clientWidth >= 1024));
  await page.locator('[phx-click=device][value=phone]').click();
  await preview.locator('[value=phone][aria-pressed=true]').waitFor();
  assert(await preview.locator("iframe").evaluate(el => el.clientWidth <= 390));
  await closePreview();
  for (const [field, label] of [["services","Занятия"],["performers","Тренеры"]]) {
    if (field === "performers" && process.argv[2] === "master") continue;
    const select = page.locator('[data-field-name="settings[' + field + ']"]');
    await select.getByRole("combobox").press("Enter");
    await page.getByRole("option", {name:label, exact:true}).click();
    await openPreview();
    await stage.getByText(new RegExp("^" + label + " ")).first().waitFor();
    await closePreview();
  }
  const chooser = page.waitForEvent("filechooser");
  await page.locator("[data-cover-new]").click();
  const png = await page.evaluate(() => {
    const canvas = document.createElement("canvas");
    canvas.width = 900;
    canvas.height = 1400;
    canvas.getContext("2d").fillRect(0,0,900,1400);
    return canvas.toDataURL().split(",")[1];
  });
  await (await chooser).setFiles({name:"vertical.png",mimeType:"image/png",buffer:Buffer.from(png,"base64")});
  await page.locator("#page-cover-crop cropper-selection:focus").waitFor();
  await page.locator("#page-cover-crop [data-crop-apply]").click();
  const crop = page.locator("[data-cover-original]");
  await crop.waitFor();
  const original = await crop.getAttribute("data-cover-original");
  await crop.click();
  await page.locator("#page-cover-crop cropper-selection:focus").waitFor();
  await page.keyboard.press("Escape");
  await page.locator("#page-cover-crop cropper-selection").waitFor({state: "detached"});
  await page.locator("[data-cover-original]:focus").waitFor();
  await page.locator('[name="settings[button_color]"]').fill("#132435");
  await openPreview();
  await frame.locator('.visit-page[style*="#132435"]').waitFor();
  await button("Записаться · Pilates").waitFor();
  await closePreview();
  await page.getByText("Добавить второй цвет",{exact:true}).click();
  await openPreview();
  await frame.locator('.visit-page[style*="78273B"]').waitFor();
  await closePreview();
  const gradient = page.locator('[name="settings[gradient_color]"]');
  await gradient.fill("");
  await page.locator('[phx-click=page-colors][value=remove]').waitFor();
  await gradient.pressSequentially("#ffffff");
  await page.getByText(/Текст не читается/).first().waitFor();
  await page.getByText("Сбросить цвета",{exact:true}).click();
  await page.locator('[name="settings[gradient_color]"]').waitFor({state:"detached"});
  for (const key of ["button_color", "icon_color"]) {
    assert.equal(await page.locator('[name="settings[' + key + ']"]').inputValue(), "#48010C");
  }
  assert.equal((await crop.getAttribute("data-cover-original")).split("/").at(-2), original.split("/").at(-2));
  await page.locator(".booking-cover img").evaluate(img => img.decode());
  await openPreview();
  for (const device of ["desktop", "phone"]) {
    await page.locator(`[phx-click=device][value=${device}]`).click();
    await stage.locator(".store-cover img").waitFor();
    assert.equal(await stage.locator(".store-hero img").count(), 1);
    assert.equal(await stage.locator(".store-services .booking-primary").first().evaluate(el =>
      getComputedStyle(el).backgroundColor), "rgb(72, 1, 12)");
    if (bilingual) {
      await stage.locator(".store-services .store-details").filter({hasText:"Pilates"}).click();
      await stage.locator(".detail-staff .store-details").filter({hasText:"Анна"}).click();
    }
    await stage.locator("[data-all=works]").click();
    await stage.locator(".store-grid button").first().click();
    await stage.locator("dialog[open]").waitFor();
    await page.keyboard.press("Escape");
    await frame.locator("[data-preview-reset]").click();
    await button("Записаться · Pilates").click();
    if (process.argv[2] === "pro") await button("Анна").click();
    await button("Найти ближайшее время").click();
    await stage.locator(".visit-times button").last().click();
    await stage.locator("[name=name]").waitFor();
    await frame.locator("[data-preview-reset]").click();
    await button("Записаться · Pilates").waitFor();
  }
  await closePreview();
  await page.locator('button[form="publication-settings"]').click();
  await page.getByText("Настройки сохранены.", {exact:true}).first().waitFor();
  await openPreview();
  await stage.locator(".store-cover img").evaluate(img => img.decode());
  await closePreview();
  await page.getByRole("button", {name:"Убрать",exact:true}).click();
  await page.locator("#publication-settings[data-dirty]").waitFor();
  await openPreview();
  await stage.locator(".store-cover img").waitFor({state:"detached"});
  await button("Записаться · Pilates").waitFor();
  assert.deepEqual(errors, []);
} catch (e) {
  console.error(errors, (await page.locator("body").innerText()).slice(-800), await stage.innerText({timeout:500}).catch(() => ""));
  throw e;
} finally {
  await browser.close();
}
