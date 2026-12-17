// Run from the repository root. Use the synthetic demo password only.
const { chromium } = require("playwright");
const path = require("node:path");
const assert = require("node:assert/strict");
const check = require(path.resolve(process.argv[2]));
async function login(page, user) {
  const password = process.env.RITMICA_DEMO_PASSWORD;
  assert(password, "Set RITMICA_DEMO_PASSWORD from the local demo fixture");
  const area = user === "owner" ? "operator" : "admin";
  await page.goto("http://127.0.0.1:4000/" + area + "/sign-in");
  await page.fill("[name=email]", user + "@example.test");
  await page.fill("[name=password]", password);
  await page.press("[name=password]", "Enter");
  await page.waitForURL((u) => !u.pathname.endsWith("sign-in"));
}
(async () => {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM_PATH});
  try {
    await check(browser, login);
  } finally {
    await browser.close();
  }
})();
