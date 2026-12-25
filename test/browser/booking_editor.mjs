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
  const photoLink = page.getByRole("link", {name: "Описание и фото локации", exact: true});
  await page.locator(".phx-connected #publication-settings").waitFor();
  await photoLink.waitFor();
  assert.equal(await page.locator("[data-cover-new]").count(), 0);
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
  await openPreview();
  for (const device of ["desktop", "phone"]) {
    await page.locator(`[phx-click=device][value=${device}]`).click();
    await stage.locator(".store-gallery-open img").first().waitFor();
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
  await stage.locator(".store-gallery-open img").first().evaluate(img => img.decode());
  await closePreview();
  await photoLink.click();
  const branch = page.locator(".phx-connected form[id^='editor-branch-']");
  const gallery = branch.locator("[id^='branch-gallery-']");
  const galleryPicker = gallery.locator("input[type=file]");
  const galleryRows = gallery.locator(".photo-gallery-row");
  await galleryRows.nth(bilingual ? 2 : 0).waitFor();
  const count = await galleryRows.count();
  const data = await page.evaluate(() => {
    const canvas = document.createElement("canvas");
    canvas.width = 900;
    canvas.height = 1400;
    canvas.getContext("2d").fillRect(0, 0, canvas.width, canvas.height);
    return canvas.toDataURL().split(",")[1];
  });
  const image = {name: "vertical.png", mimeType: "image/png", buffer: Buffer.from(data, "base64")};
  await galleryPicker.setInputFiles(image);
  const galleryCrop = gallery.locator("dialog[open]");
  const selection = galleryCrop.locator("cropper-selection");
  await galleryCrop.locator("cropper-selection:focus").waitFor();
  assert(await selection.evaluate(el => Math.abs(el.width - el.height) < 1));
  await galleryCrop.locator("[data-crop-apply]").click();
  await galleryRows.nth(count).locator("img").evaluate(async img => {
    await img.decode();
    if (img.naturalWidth < 200 || img.naturalWidth > 900 || img.naturalWidth !== img.naturalHeight) {
      throw new Error(`Expected square gallery photo, got ${img.naturalWidth} × ${img.naturalHeight}`);
    }
  });
  const direction = galleryRows.nth(count).locator("[data-directions-photo]");
  await direction.check();
  if (!bilingual) {
    const avatar = branch.locator("[id^='branch-logo-'][data-portrait]");
    const choose = avatar.locator("[data-surface] button").first();
    await choose.waitFor();
    await avatar.locator("input[type=file]").setInputFiles(image);
    const dialog = avatar.locator("dialog[open]");
    await dialog.locator("cropper-selection:focus").waitFor();
    await page.keyboard.press("ArrowRight");
    await dialog.locator("[data-crop-apply]").click();
    await avatar.locator("[data-surface] button:focus").first().waitFor();
    await avatar.locator("[data-surface] img").evaluate(async img => {
      await img.decode();
      if (img.naturalWidth !== 480 || img.naturalHeight !== 480) throw new Error("Expected 480 × 480 avatar");
    });
  }
  await branch.getByRole("button", {name: "Сохранить", exact: true}).click();
  await branch.locator("[data-gallery-list] img").nth(count).waitFor();
  await branch.locator("input[name=media_json]:disabled").waitFor({state: "attached"});
  await page.reload();
  await galleryRows.nth(count).locator("img").waitFor();
  assert(await direction.isChecked());
  const reframe = galleryRows.nth(count).getByRole("button", {name: "Изменить кадр", exact: true});
  await reframe.click();
  await galleryCrop.locator("cropper-selection:focus").waitFor();
  await page.keyboard.press("Escape");
  await reframe.waitFor();
  assert(await reframe.evaluate(el => el === document.activeElement));
  if (!bilingual) {
    await branch.locator("[id^='branch-logo-'] [data-surface] img").evaluate(async img => {
      await img.decode();
      if (img.naturalWidth !== 480 || img.naturalHeight !== 480) throw new Error("Avatar was not saved");
    });
  }
  assert.deepEqual(errors, []);
} catch (e) {
  console.error(errors, (await page.locator("body").innerText()).slice(-800), await stage.innerText({timeout:500}).catch(() => ""));
  throw e;
} finally {
  await browser.close();
}
