import assert from "node:assert/strict";
import { chromium } from "playwright-core";

const browser = await chromium.launch({channel: "chrome"});
try {
  const page = await browser.newPage({baseURL: "http://localhost:4000", hasTouch: true});
  const errors = [];
  const uploads = [];
  page.on("pageerror", error => errors.push(error.message));
  page.on("response", response => {
    if (response.request().method() === "PUT") uploads.push({status: response.status()});
  });
  page.on("requestfailed", request => {
    if (request.method() === "PUT") uploads.push({error: request.failure()?.errorText});
  });
  page.setDefaultTimeout(8000);
  await page.goto("/panel/sign-in");
  await page.locator("input[name=email]").fill(process.env.TEST_EMAIL);
  await page.locator("#work-password").fill(process.env.TEST_PASSWORD);
  await page.locator("#work-password").press("Enter");
  const skip = page.locator("button[value=skip]");
  await Promise.race([skip.waitFor(), page.waitForURL("**/panel/companies/**")]);
  if (await skip.isVisible()) await skip.click();
  await page.waitForURL("**/panel/companies/**");
  await page.goto(process.env.PROFILE);
  await page.locator(".phx-connected").first().waitFor();
  await page.locator("#staff-edit").click();

  const upload = page.locator("[phx-hook=PhotoUpload]");
  const dialog = upload.locator("[data-photo-crop]");
  const picker = upload.locator("[data-photo-file]");
  const trigger = upload.locator("[data-photo-select]");
  const recrop = upload.locator("[data-photo-recrop]");
  const selection = dialog.locator("cropper-selection");
  const image = dialog.locator("cropper-image");
  const canvas = dialog.locator("cropper-canvas");
  const rect = () => selection.evaluate(el => ({x: el.x, y: el.y, width: el.width, height: el.height}));
  const fractions = () => selection.evaluate(el => {
    const canvas = el.parentElement.getBoundingClientRect();
    const image = el.parentElement.querySelector("cropper-image").getBoundingClientRect();
    return {
      x: (el.x - image.left + canvas.left) / image.width,
      y: (el.y - image.top + canvas.top) / image.height,
      width: el.width / image.width,
      height: el.height / image.height
    };
  });

  async function checkBounds(width) {
    const frame = await selection.boundingBox();
    const photo = await image.boundingBox();
    assert.ok(frame.width > 0 && Math.abs(frame.width - frame.height) < 0.1);
    assert.ok(frame.x >= photo.x - 0.1 && frame.y >= photo.y - 0.1);
    assert.ok(frame.x + frame.width <= photo.x + photo.width + 0.1);
    assert.ok(frame.y + frame.height <= photo.y + photo.height + 0.1);
    assert.ok(photo.x >= 0 && photo.x + photo.width <= width + 0.1);
    assert.ok(Math.abs(photo.width / photo.height - 0.5) < 0.001, "EXIF portrait orientation");
  }

  async function drag(locator, dx, dy, touch = false) {
    const box = await locator.boundingBox();
    const x = box.x + box.width / 2;
    const y = box.y + box.height / 2;
    if (touch) {
      const session = await page.context().newCDPSession(page);
      await session.send("Input.dispatchTouchEvent", {type: "touchStart", touchPoints: [{x, y}]});
      for (let i = 1; i <= 8; i++) {
        await session.send("Input.dispatchTouchEvent", {
          type: "touchMove", touchPoints: [{x: x + dx * i / 8, y: y + dy * i / 8}]
        });
      }
      await session.send("Input.dispatchTouchEvent", {type: "touchEnd", touchPoints: []});
      await session.detach();
    } else {
      await page.mouse.move(x, y);
      await page.mouse.down();
      await page.mouse.move(x + dx, y + dy, {steps: 8});
      await page.mouse.up();
    }
  }

  async function applyAndSave() {
    await upload.locator("[data-crop-apply]").click();
    try {
      await upload.locator("[data-photo-preview]").waitFor();
    } catch (error) {
      throw new Error(JSON.stringify({
        uploads, errors,
        message: await upload.locator("[data-photo-error]").textContent(),
        status: await upload.locator("[data-photo-status]").textContent()
      }) + "\n" + error.message);
    }
    await page.locator("#staff-edit-dialog button[type=submit]").first().click();
    await page.locator("#staff-edit-dialog").waitFor({state: "detached"});
    await page.getByRole("status").filter({hasText: "Фотография обрабатывается."}).waitFor();
  }

  if (process.env.PHOTO_MODE === "recrop") {
    await page.setViewportSize({width: 390, height: 800});
    await recrop.click();
    await dialog.locator("cropper-selection:focus").waitFor();
    await checkBounds(390);
    const expected = JSON.parse(process.env.EXPECTED_CROP);
    const restored = await fractions();
    for (const key of ["x", "y", "width", "height"]) {
      assert.ok(Math.abs(restored[key] - expected[key]) < 0.003, "restored crop " + key);
    }
    const before = await rect();
    await selection.press("-");
    await selection.press("ArrowDown");
    assert.ok((await rect()).width < before.width);
    await checkBounds(390);
    await applyAndSave();
    assert.deepEqual(uploads, [], "recropping from original must not upload another original");
  } else {
    // JPEG with a real orientation=6 EXIF marker. The encoded 400x200 landscape
    // must display as a 200x400 portrait and use that geometry on the server.
    const jpeg = Buffer.from(await page.evaluate(() => {
      const canvas = document.createElement("canvas");
      canvas.width = 400;
      canvas.height = 200;
      const ctx = canvas.getContext("2d");
      ctx.fillStyle = "red";
      ctx.fillRect(0, 0, 200, 200);
      ctx.fillStyle = "blue";
      ctx.fillRect(200, 0, 200, 200);
      return canvas.toDataURL("image/jpeg", .95).split(",")[1];
    }), "base64");
    const exif = Buffer.from([
      0xff, 0xe1, 0x00, 0x22, 0x45, 0x78, 0x69, 0x66, 0, 0,
      0x49, 0x49, 0x2a, 0, 8, 0, 0, 0, 1, 0,
      0x12, 0x01, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0
    ]);
    const oriented = {
      name: "exif-photo.jpg",
      mimeType: "image/jpeg",
      buffer: Buffer.concat([jpeg.subarray(0, 2), exif, jpeg.subarray(2)])
    };

    for (const width of [1440, 390]) {
      await page.setViewportSize({width, height: 800});
      await trigger.focus();
      await picker.setInputFiles(oriented);
      await dialog.locator("cropper-selection:focus").waitFor();
      assert.ok(await dialog.evaluate(el => el.matches(":modal")));
      await checkBounds(width);
      assert.equal(await dialog.locator('cropper-handle[action$="-resize"]').count(), 4);
      assert.equal(await dialog.locator(".staff-crop-corner").count(), 4);
      assert.equal(await dialog.locator("input[type=range]").count(), 0);

      await page.keyboard.press("Tab");
      await page.keyboard.press("Shift+Tab");
      await dialog.locator("cropper-selection:focus").waitFor();
      assert.equal(await selection.evaluate(el => getComputedStyle(el).outlineStyle), "solid");
      const initial = await rect();
      const transform = await image.evaluate(el => el.$getTransform());
      await selection.press("ArrowDown");
      assert.ok((await rect()).y > initial.y);
      const beforeDrag = await rect();
      await drag(selection, 0, 16, width === 390);
      assert.ok((await rect()).y > beforeDrag.y);
      await checkBounds(width);
      const beforeResize = await rect();
      await drag(selection.locator('cropper-handle[action="se-resize"]'), -22, -22, width === 390);
      assert.ok((await rect()).width < beforeResize.width);
      await checkBounds(width);
      await drag(selection, 150, 100, width === 390);
      await checkBounds(width);
      assert.deepEqual(await image.evaluate(el => el.$getTransform()), transform);

      // A tiny frame must have a usable move target even with four resize
      // handles. The center must stay draggable for mouse and touch alike.
      for (let i = 0; i < 40 && (await rect()).width > 20.01; i++) {
        await selection.press("-");
      }
      const minimum = await rect();
      assert.ok(minimum.width >= 19.9 && minimum.width <= 20.1);
      const centerAction = await selection.evaluate(el => {
        const {x, y, width, height} = el.getBoundingClientRect();
        return document.elementFromPoint(x + width / 2, y + height / 2)?.getAttribute("action");
      });
      assert.equal(centerAction, "move");

      const frameBox = await selection.boundingBox();
      const photoBox = await image.boundingBox();
      const dy = frameBox.y + frameBox.height + 12 > photoBox.y + photoBox.height ? -10 : 10;
      await drag(selection, 0, dy, width === 390);
      const movedMinimum = await rect();
      assert.ok(Math.abs(movedMinimum.y - minimum.y) > 5);
      assert.ok(Math.abs(movedMinimum.width - minimum.width) < 0.1);
      await checkBounds(width);

      const beforeLayout = await fractions();
      const alternate = width === 1440 ? 390 : 1440;
      const canvasWidth = (await canvas.boundingBox()).width;
      await page.setViewportSize({width: alternate, height: 560});
      await page.waitForFunction(old => Math.abs(document.querySelector("cropper-canvas").getBoundingClientRect().width - old) > 5, canvasWidth);
      // The canvas resizes before ResizeObserver updates the crop transform.
      await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))));
      await checkBounds(alternate);
      const afterLayout = await fractions();
      for (const key of ["x", "y", "width", "height"]) {
        assert.ok(Math.abs(beforeLayout[key] - afterLayout[key]) < 0.005, "responsive crop " + key);
      }
      await page.keyboard.press("Escape");
      await dialog.waitFor({state: "hidden"});
      assert.ok(await trigger.evaluate(el => document.activeElement === el));
      assert.ok(await page.locator("#staff-edit-dialog").evaluate(el => el.matches(":modal")));
    }

    await picker.setInputFiles({name: "broken.txt", mimeType: "text/plain", buffer: Buffer.from("data")});
    await upload.locator("[data-photo-error]").waitFor();
    assert.ok(await upload.locator("[data-photo-error]").textContent());

    if (process.env.RITMICA_BROWSER_MEDIA === "1") {
      await picker.setInputFiles(oriented);
      await dialog.locator("cropper-selection:focus").waitFor();
      await selection.press("-");
      await selection.press("ArrowDown");
      await applyAndSave();
      assert.ok(uploads.some(upload => upload.status === 200), "real presigned PUT succeeds");
    }
  }
  if (!process.env.PHOTO_MODE) {
    await page.goto(process.env.PROFILE);
    await page.locator(".phx-connected").first().waitFor();
    await page.locator("[data-edit-portfolio]").first().click();
    await page.locator('[id^="works-"] input[type=file]:focus').waitFor();
    assert.ok(page.url().includes(process.env.LOCATION));
    await page.goto(process.env.LOCATION);
    await page.locator(".phx-connected").first().waitFor();
    await page.locator('button[aria-controls^="branch-photos-"]').click();
    const works = page.locator('[id^="works-"][id$="-location"]');
    const file = works.locator('input[type=file]');
    const photo = "priv/static/brand/exports/png/ritmica-symbol-light-128.png";
    const crop = works.locator("cropper-selection:focus");
    for (const width of [320,390,768,1440]) {
      await page.setViewportSize({width,height:800});
      await file.setInputFiles(photo);
      await crop.waitFor();
      await crop.press("-");
      await crop.press("ArrowDown");
      if (width === 1440) {
        await works.locator("[data-crop-apply]").click();
        await works.locator("[data-gallery-list] img").waitFor();
        await works.locator("[data-reframe]").click();
        await crop.waitFor();
      }
      await page.keyboard.press("Escape");
      await works.locator("dialog").waitFor({state:"hidden"});
      assert.equal(await works.locator("[data-gallery-list] img").count(), width === 1440 ? 1 : 0);
      assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    }
    await page.locator('button[aria-controls^="branch-location-"]').click();
    await page.route("https://www.openstreetmap.org/**", route => route.abort());
    await page.route("https://tiles.openfreemap.org/**", route => route.abort());
    await page.locator('input[name="address"]').fill("Rue de Rivoli");
    await page.locator('[name="map_point[lat]"]').fill("48.85");
    await page.locator('[name="map_point[lon]"]').fill("2.35");
    await page.locator("[data-preview-point]").click();
    assert.equal(await page.locator("[data-map-preview] iframe").count(),1);
    const confirmedPoint = page.locator('[name="map_point[confirmed]"][type="checkbox"]');
    await confirmedPoint.check();
    await page.locator('input[name="address"]').fill("Paris");
    assert.equal(await page.locator("[data-map-preview] iframe").count(),0);
    assert.equal(await page.locator('[name="map_point[lat]"]').inputValue(),"48.85");
    assert.equal(await page.locator('[name="map_point[lon]"]').inputValue(),"2.35");
    assert.equal(await confirmedPoint.isChecked(),false);
    await confirmedPoint.check();
    await page.locator('form[id^="editor-branch-"] button[type=submit]').last().click();
    await page.waitForFunction(() => document.querySelector('[id^="works-"][id$="-location"]')?.dataset.photos.length > 2);
    await page.reload();
    await page.locator(".phx-connected").first().waitFor();
    assert.equal(await page.locator('[name="map_point[lat]"]').inputValue(),"48.85");
    await page.locator('button[aria-controls^="branch-photos-"]').click();
    await works.locator("[data-reframe]").click();
    await crop.waitFor();
    await page.keyboard.press("Escape");
    await works.locator("[data-reframe]:focus").waitFor();
    await works.locator("[data-reframe]").click();
    await crop.waitFor();
    await crop.press("-");
    await works.locator("[data-crop-apply]").click();
    await page.waitForFunction(() => document.querySelector('[name="works[location_json]"]')?.value.includes("ref"));
    await page.locator('form[id^="editor-branch-"] button[type=submit]').last().click();
    await page.waitForFunction(() => JSON.parse(document.querySelector('[id^="works-"][id$="-location"]').dataset.photos)[0].crop.width < 0.85);
  }
  assert.deepEqual(errors, []);
} finally {
  await browser.close();
}
