import assert from "node:assert/strict";
import { chromium } from "playwright-core";

const browser = await chromium.launch({channel: "chrome"});
try {
  const url = "http://localhost:4000";
  const page = await browser.newPage({baseURL: url});
  page.setDefaultTimeout(7500);
  await page.context().addCookies([{url,name: "_ritmica_work",value: process.env.COOKIE}]);
  for (const width of [1440,390,320]) {
    await page.setViewportSize({width,height: 800});
    await page.goto(process.env.CAMPAIGNS);
    await page.locator(".phx-connected #growth-open").press("Enter");
    const drawer = page.locator("#growth-sheet:modal");
    await drawer.locator("#campaign-title:focus").waitFor();
    await drawer.getByRole("combobox").nth(1).press("Enter");
    await page.getByRole("option", {name: "Аудитория",exact:true}).click();
    await drawer.getByText("Статус клиента · Новый").waitFor();
    await drawer.locator("textarea").fill("Тест рассылки");
    await drawer.getByRole("button",{name:"Проверить аудиторию"}).press("Enter");
    await drawer.locator("#campaign-audience").getByText(/Новый/).waitFor();
    assert.ok(await drawer.evaluate(el => el.scrollWidth <= el.clientWidth + 1));
    await drawer.locator("#growth-launch").press("Enter");
    const results = page.locator("#growth-campaign-result");
    await results.getByText("Из них вернулись").waitFor();
    await results.locator('[id^="client-open-"]').first().press("Enter");
    await page.locator("#customer-card:modal #customer-lifecycle").getByText(/Новый/).first().waitFor();
    await page.keyboard.press("Escape");
    await page.locator("#customer-card").waitFor({state: "detached"});
    await results.locator('[id^="client-open-"]:focus').waitFor();
    const back = page.locator("header").getByRole("link",{name:"К списку",exact:true});
    await back.click();
    await page.waitForURL(url+process.env.CAMPAIGNS);
    await page.locator("#growth-campaign-list table").waitFor();
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "campaign list " + width);
  }
} finally {
  await browser.close();
}
