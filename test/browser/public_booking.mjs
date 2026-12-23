import assert from "node:assert/strict";
import { chromium } from "playwright-core";

const browser = await chromium.launch({channel: "chrome"});
try {
  for (const [width, lang] of [[390, "ru"], [1440, "en"]]) {
    const page = await browser.newPage({viewport: {width, height: 820}});
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    page.setDefaultTimeout(5000);
    await page.route("http://localhost:4000/host", route => route.fulfill({
      contentType: "text/html",
      body: `<div data-ritmica-booking="studio">
        <button data-ritmica-open="studio" aria-haspopup="dialog">Open</button>
        <dialog><iframe width="${width - 130}" height="610"
          src="/public/browser-booking/form?embed=modal&lang=${lang}"></iframe></dialog>
        </div><script src="/work-assets/booking-embed.js"></script>`
    }));
    await page.goto("http://localhost:4000/host");
    const open = page.locator("button");
    await open.press("Enter");
    const frame = page.frames().find(f => f.parentFrame());
    await frame.locator("[data-booking-mounted]").waitFor();
    const caption = frame.locator(".booking-footer > span");
    assert.equal(await caption.innerText(), lang === "ru" ? "В партнерстве с" : "In partnership with");
    const signature = frame.getByRole("link", {name: "Ritmica", exact: true});
    await signature.locator("img").evaluate(img => img.decode());
    assert(await signature.evaluate(link => link.scrollWidth <= link.parentElement.clientWidth));
    const captionColor = await caption.evaluate(el => getComputedStyle(el).color);
    await signature.hover();
    assert.equal(await signature.evaluate(el => getComputedStyle(el, "::after").backgroundColor), "rgb(181, 25, 45)");
    assert.equal(await caption.evaluate(el => getComputedStyle(el).color), captionColor);
    await caption.hover();
    assert.equal(await signature.locator("img").evaluate(el => getComputedStyle(el).opacity), "1");
    await frame.evaluate(() => import("/work-assets/public-booking.js?again"));
    await page.evaluate(() => {
      window.replies = [];
      window.addEventListener("message", e => {
        if (e.data?.type === "ritmica:dirty") window.replies.push(e.data.language);
      });
    });
    await frame.evaluate(() => {
      const data = {type: "ritmica:connect", version: 1};
      for (const [source, origin] of [[window, location.origin], [parent, "https://invalid.example"], [parent, location.origin]]) {
        window.dispatchEvent(new MessageEvent("message", {source, origin, data}));
      }
    });
    await page.waitForFunction(() => window.replies.length > 0);
    const about = frame.locator("[data-booking-about]");
    await about.press("Enter");
    const dialog = frame.locator("[data-booking-about-dialog]:modal");
    await dialog.waitFor();
    await frame.evaluate(() => { window.closedAbout = new Promise(resolve => document.querySelector("[data-booking-about-dialog]").addEventListener("close", () => resolve(true), {once: true})); });
    assert.equal(await dialog.locator("h2").innerText(), lang === "en" ? "About the studio" : "О студии");
    await page.keyboard.press("Escape");
    await frame.evaluate(() => window.closedAbout);
    await frame.locator("[data-booking-about]:focus-visible").waitFor();
    assert.match(await about.evaluate(el => getComputedStyle(el, "::after").content), /↗/);
    const select = frame.locator("[data-booking-language] [role=combobox]");
    await select.focus();
    await select.press("ArrowDown");
    await frame.locator("[role=listbox] input:checked:focus").waitFor();
    assert.equal(await frame.locator("[role=listbox] input:focus").inputValue(), lang);
    await page.keyboard.press("Escape");
    await frame.locator("[data-booking-language] [role=combobox]:focus-visible").waitFor();
    const stage = frame.locator("[data-booking-stage]");
    await stage.locator(".booking-path").first().click();
    if (await stage.locator(".booking-choice").count() === 1 && !await stage.locator("input[type=search]").count()) {
      await stage.locator(".booking-choice").click();
    }
    const search = stage.getByRole("searchbox");
    const icon = stage.locator(".ritmica-search-icon");
    await icon.waitFor();
    await search.fill("yoGA");
    await stage.getByText("Yoga", {exact: true}).first().waitFor();
    assert(!await stage.getByText("Pilates", {exact: true}).count());
    assert(await icon.isHidden());
    await search.fill("");
    await icon.waitFor();
    await stage.getByText("Pilates", {exact: true}).first().waitFor();
    await search.blur();
    await page.keyboard.press("Escape");
    await page.locator("button:focus-visible").waitFor();
    assert.deepEqual(await page.evaluate(() => window.replies), [lang]);
    assert.deepEqual(errors, []);
    await page.close();
  }
} finally {
  await browser.close();
}
