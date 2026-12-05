const { test } = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { resolve } = require("node:path");
const { JSDOM } = require("jsdom");

test("one-branch service-first path, lost slot, retry, confirmation and history", async () => {
  const dom = new JSDOM(
    '<main id="public-booking" data-api="/form"><nav data-booking-navigation hidden></nav><p data-booking-status></p><div data-booking-stage></div></main>',
    { url: "https://studio.example.test", runScripts: "outside-only" }
  );
  const { window } = dom;
  const { document } = window;
  window.crypto.randomUUID = require("node:crypto").randomUUID;
  const root = document.querySelector("main");
  const offer = {
    branch: { id: 1, name: "Main", time_zone: "UTC" },
    service: { id: 2, name: "Pilates", duration_minutes: 30 },
    performer: { id: 3, name: "Ирина" }, price_minor: 150000, currency: "RUB"
  };
  root.dataset.config = JSON.stringify({
    catalog: { slug: "audit", offerings: [offer] }, available_login_methods: ["guest"],
    content: { blocks: {}, paths: ["service_first"], fields: [], consents: [] }
  });
  let attempts = 0;
  let visits = [];
  const first = {
    id: 505, service_id: 2, service_name: "Pilates", branch_id: 1, branch_name: "Main",
    time_zone: "UTC", performer_id: 3, status: "confirmed", can_cancel: true, can_reschedule: true
  };
  window.sessionStorage.setItem("ritmica-booking:audit", "test-session");
  window.fetch = async (url, options) => {
    let data;
    if (url === "/form/login") data = { authenticated: true, contact_verified: true };
    else if (url.startsWith("/form/availability?")) {
      const day = new URL(url, window.location).searchParams.get("date");
      data = { slots: [{
        ...offer, performer_id: 3, starts_at: day + (attempts ? "T12:00:00Z" : "T10:00:00Z")
      }] };
    } else if (url === "/form/bookings" && options.method === "GET") {
      assert.equal(options.headers.Authorization, "Bearer test-session");
      data = visits;
    } else if (url === "/form/bookings/505/cancel") {
      assert.ok(options.headers["Idempotency-Key"]);
      assert.ok(JSON.parse(options.body).reason);
      visits = [{...visits[0], status: "cancelled", can_cancel: false, can_reschedule: false}];
      data = [505];
    } else if (url === "/form/bookings/505/repeat") {
      data = {branch_id: 1, service_id: 2};
    } else {
      assert.equal(url, "/form/bookings");
      assert.equal(JSON.parse(options.body).name, "Аудит");
      if (++attempts === 1) return { ok: false, json: async () => ({ error: "unavailable" }) };
      visits = [{...first, starts_at: JSON.parse(options.body).requests[0].starts_at}];
      data = [505];
    }
    return { ok: true, json: async () => ({ data }) };
  };
  const settle = () => new Promise(resolve => setImmediate(resolve));
  async function click(label) {
    const button = [...root.querySelectorAll("button")].find(b => !b.closest("[hidden]") && b.textContent.includes(label));
    assert.ok(button, label);
    button.click();
    await settle();
  }
  try {
    window.eval(readFileSync(resolve(__dirname, "../../../priv/static/public-booking.js"), "utf8"));
    await settle();
    assert.equal(root.querySelector("h2").textContent, "Выберите услугу");
    await click("Pilates");
    await click("Ирина");
    await click("10:00");
    const name = root.querySelector("input[name=name]");
    name.value = "Аудит";
    name.dispatchEvent(new window.Event("input"));
    await click("Назад");
    await click("10:00");
    assert.equal(root.querySelector("input[name=name]").value, "Аудит");
    await click("Подтвердить запись");
    assert.match(root.querySelector("[data-booking-status]").textContent, /время уже занято/);
    await click("12:00");
    await click("Подтвердить запись");
    assert.equal(root.querySelector("h2").textContent, "Запись подтверждена");
    assert.match(root.textContent, /Номер записи: 505/);
    await click("Мои записи");
    assert.equal(root.querySelector("h2").textContent, "Мои записи");
    assert.match(root.querySelector(".booking-history").textContent, /Pilates.*Main.*Подтверждена/);
    await click("Отменить");
    await click("Подтвердить отмену");
    assert.match(root.querySelector(".booking-history").textContent, /Отменена/);
    await click("Записаться повторно");
    assert.equal(root.querySelector("h2").textContent, "Выберите специалиста");
  } finally {
    dom.window.close();
  }
});
