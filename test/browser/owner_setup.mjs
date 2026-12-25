import assert from "node:assert/strict";
import { mkdir } from "node:fs/promises";
import { join } from "node:path";
import { chromium } from "playwright-core";

const origin = "http://localhost:4000";
const scenarios = JSON.parse(process.env.OWNER_SETUP_BROWSER_SCENARIOS);
const baseline = process.env.RITMICA_SETUP_CAPTURE_BASELINE === "1";
const output = process.env.RITMICA_SETUP_CAPTURE_DIR;
const browser = await chromium.launch({ channel: "chrome" });
const failures = [];

async function browserContext(scenario, width, height, theme) {
  const context = await browser.newContext({
    baseURL: origin,
    viewport: { width, height },
    colorScheme: theme,
    deviceScaleFactor: 1
  });

  if (scenario.cookie) {
    await context.addCookies([
      { name: "_ritmica_work", value: scenario.cookie, url: origin }
    ]);
  }

  return context;
}

function currentPath(page) {
  const url = new URL(page.url());
  return url.pathname + url.search;
}

async function open(page, path, scenario) {
  const response = await page.goto(path);
  assert.equal(response.status(), 200, page.url());
  if (scenario.cookie) await page.locator(".phx-connected").first().waitFor();
}

async function checkLayout(page, width, height, theme, scenario) {
  const viewport = await page.evaluate(() => [innerWidth, innerHeight, document.documentElement.scrollWidth]);
  assert.deepEqual(viewport.slice(0, 2), [width, height]);

  if (scenario.cookie || !baseline) {
    assert.equal(await page.locator("html").getAttribute("data-theme"), theme, page.url());
  }

  if (!baseline) {
    assert(viewport[2] <= width, `${page.url()}: page wider than ${width}px`);
  }
}

async function selectOtherBranch(page, branch) {
  const select = page.locator("#setup-location-select");
  const trigger = select.getByRole("combobox");
  const option = select.locator(`[role=option][data-value="${branch}"]`);
  await trigger.press("ArrowDown");
  await option.waitFor();
  await page.keyboard.press("Escape");
  await select.locator("[role=combobox]:focus").waitFor();

  await trigger.press("ArrowDown");
  await option.click();
  const submit = page.locator("#setup-location-form button[type=submit]");
  if (await submit.isVisible()) await submit.press("Enter");

  await page.waitForURL(url => url.searchParams.get("location") === String(branch));
  await select.locator(`[aria-selected=true][data-value="${branch}"]`).waitFor({ state: "attached" });
  await page.locator("#setup-step-assignment[data-complete=false]").waitFor();
  await page.locator("#setup-step-staff[data-complete=false]").waitFor();
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
}

async function checkScenario(page, name, scenario) {
  const panel = page.locator("#setup-panel");

  switch (name) {
    case "sign-in": {
      const registration = page.locator('a[href="/panel/register"]').first();
      await registration.focus();
      await page.keyboard.press("Tab");
      await page.keyboard.press("Shift+Tab");
      assert(await registration.evaluate(el => el === document.activeElement));
      await registration.press("Enter");
      await page.waitForURL("**/panel/register");
      await page.getByRole("heading", { level: 1, name: /Регистрация/ }).waitFor();
      break;
    }

    case "invitation":
      await page.getByRole("heading", { level: 1, name: /Регистрация/ }).waitFor();
      await page.locator('input[autocomplete="username"]').waitFor();
      break;

    case "pending-master":
      assert.equal(await page.locator("#setup-step-workspace[data-complete=true]").count(), 0);
      await page.locator("#setup-profile-step #owner-setup").waitFor();
      break;

    case "pending-pro":
      await page.locator("#setup-profile-step #owner-setup").waitFor();
      break;

    case "new-pro":
      await panel.waitFor();
      await page.locator("#setup-step-location[data-complete=false]").waitFor();
      await page.locator("#setup-next").press("Enter");
      await page.locator("#branch-create-dialog").waitFor();
      await page.locator("#branch-create-dialog [data-group-close]:focus").waitFor();
      await page.keyboard.press("Escape");
      await page.locator("#branch-create-dialog").waitFor({ state: "hidden" });
      if (!(await panel.isVisible())) await page.locator("#setup-return").press("Enter");
      await panel.waitFor();
      break;

    case "master":
      await panel.waitFor();
      await page.locator("#setup-step-window").waitFor();
      assert.equal(await page.locator("#setup-step-staff").count(), 0);
      break;

    case "pro":
      await panel.waitFor();
      await page.locator("#setup-step-service[data-complete=true]").waitFor();
      await page.locator("#setup-manual-status[data-status=pending]").waitFor();
      await page.locator("#setup-public-status[data-status=disabled]").waitFor();
      await page.locator("#setup-appearance").waitFor();
      await selectOtherBranch(page, scenario.other_branch);
      break;

    case "unassigned":
      await page.locator("#setup-no-assignment").waitFor();
      assert.equal(await panel.count(), 0);
      await open(page, `${scenario.path}?setup=1`, scenario);
      assert.equal(await panel.count(), 0);
      break;

    case "settings":
      await page.locator("#setting-owner_setup").press("Enter");
      await page.waitForURL(url => url.searchParams.get("setup") === "1");
      await panel.waitFor();
      await page.locator("#setup-step-service[data-complete=true]").waitFor();
      break;
  }
}

async function completeProfile(scenario) {
  const context = await browserContext(scenario, 390, 844, "light");

  try {
    const page = await context.newPage();
    page.setDefaultTimeout(7500);
    await open(page, scenario.path, scenario);
    const profile = page.locator("#owner-setup");
    const name = profile.locator('input[name="name"]');
    const submit = profile.locator('button[type="submit"]');
    const savedName = await name.inputValue();

    await name.fill("");
    await submit.press("Enter");
    await profile.locator('input[name="name"]:focus').waitFor();
    assert.equal(currentPath(page), scenario.path);

    await name.fill(savedName);
    await submit.press("Enter");
    await page.waitForURL(url => url.searchParams.get("setup") === "1");
    await page.locator("#setup-step-profile[data-complete=true]").waitFor();
    await page.locator("#setup-step-location[data-complete=false]").waitFor();
  } finally {
    await context.close();
  }
}

try {
  if (output) await mkdir(output, { recursive: true });

  for (const [width, height] of [[1440, 900], [390, 844]]) {
    for (const theme of ["light", "dark"]) {
      for (const [name, scenario] of Object.entries(scenarios)) {
        const context = await browserContext(scenario, width, height, theme);

        try {
          const page = await context.newPage();
          page.setDefaultTimeout(7500);
          const errors = [];
          page.on("pageerror", error => errors.push(error.message));
          const path = baseline ? scenario.path : scenario.after_path ?? scenario.path;
          await open(page, path, scenario);
          await page.locator("main").first().waitFor();
          await page.evaluate(() => document.fonts.ready.then(() => undefined));

          if (output) {
            await page.screenshot({
              path: join(output, `${name}-${theme}-${width}.jpg`),
              animations: "disabled",
              type: "jpeg",
              quality: 86,
              scale: "css"
            });
            if (width === 1440 && theme === "light") {
              console.log(name, path, "→", currentPath(page));
            }
          }

          await checkLayout(page, width, height, theme, scenario);
          if (!baseline) await checkScenario(page, name, scenario);
          assert.deepEqual(errors, [], `${name} ${theme} ${width}`);
        } catch (error) {
          failures.push(new Error(`${name} ${theme} ${width}: ${error.message}`, { cause: error }));
        } finally {
          await context.close();
        }
      }
    }
  }

  if (!baseline) {
    try {
      await completeProfile(scenarios["pending-pro"]);
    } catch (error) {
      failures.push(new Error(`Pro profile form: ${error.message}`, { cause: error }));
    }
  }

  if (failures.length) throw new AggregateError(failures, "Owner setup checks failed");
} finally {
  await browser.close();
}
