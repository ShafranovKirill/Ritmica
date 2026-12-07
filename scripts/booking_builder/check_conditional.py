"""Exercise mixed booking, consent, phone login and payment on a local stand."""
import secrets
import argparse
import json
from pathlib import Path
import re
from urllib.parse import urlparse

from playwright.sync_api import expect, sync_playwright

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("work", type=Path)
parser.add_argument("origin")
args = parser.parse_args()
address = urlparse(args.origin)
if address.scheme != "http" or address.hostname not in {"127.0.0.1", "localhost"}:
    parser.error("Use a local acceptance server.")
fixture = json.loads((args.work / "fixture.json").read_text())


def group(page, title, time):
    expect(page.get_by_role("heading", name="Расписание занятий")).to_be_visible()
    page.get_by_role("button", name="Следующая неделя").click()
    page.get_by_role("button", name=re.compile(rf"{re.escape(time)}\s+{re.escape(title)}")).click()
    page.get_by_role("combobox", name="Количество мест").click()
    page.get_by_role("option", name="2", exact=True).click()
    page.get_by_role("button", name="Продолжить", exact=True).click()


def contacts(page, phone):
    page.get_by_label("Имя", exact=True).fill("Тестовый клиент")
    page.get_by_label("Телефон", exact=True).fill(phone)


with sync_playwright() as playwright:
    browser = playwright.chromium.launch()
    owner = browser.new_page(viewport={"width": 390, "height": 844})
    owner.goto(args.origin + "/admin/register")
    owner.get_by_label("Почта").fill("stage6-owner@example.test")
    owner.get_by_role("button", name="Получить код").click()
    expect(owner.get_by_label("Код подтверждения")).to_be_visible()
    mail = args.work / "owner-code"
    for _ in range(50):
        if mail.exists():
            break
        owner.wait_for_timeout(200)
    owner.get_by_label("Код подтверждения").fill(re.search(r"\b\d{6}\b", mail.read_text()).group())
    owner.get_by_role("button", name="Далее", exact=True).click()
    owner.get_by_label("Новый пароль").fill(secrets.token_urlsafe(24))
    owner.locator("form[action='/admin/verify'] button").first.click()
    owner.wait_for_url(re.compile(r".*/admin(?!/verify).*"))
    preview_path = f"/admin/organizations/{fixture['org']}/booking-preview/{fixture['payment']['id']}"
    owner.goto(args.origin + preview_path + "?example=payment&revision=2")
    expect(owner.get_by_text("Предпросмотр без создания записи")).to_be_visible()
    group(owner, "Пилатес с предоплатой", "11:00")
    owner.get_by_role("button", name="Звонок", exact=True).click()
    owner.get_by_role("button", name="Подтвердить", exact=True).click()
    owner.get_by_label("Имя", exact=True).fill("Предпросмотр")
    owner.get_by_label("Условия записи").check()
    owner.get_by_role("button", name=re.compile("Перейти к предоплате")).click()
    owner.get_by_role("button", name="Проверить оплату").click()
    expect(owner.get_by_role("heading", name="Демонстрационная запись подтверждена")).to_be_visible()

    guest = browser.new_page(viewport={"width": 390, "height": 844})
    errors = []
    guest.on("pageerror", lambda error: errors.append(str(error)))
    guest.goto(args.origin + fixture["mixed"]["path"] + "?utm_source=ignored")
    expect(guest.get_by_role("heading", name="Выберите вид записи")).to_be_visible()
    guest.get_by_role("button", name="Групповые занятия").click()
    group(guest, "Pilates", "10:00")
    contacts(guest, "+79021230121")
    guest.get_by_role("button", name="Подтвердить запись").click()
    assert guest.locator('input[type="checkbox"][required]').evaluate("input => input.validity.valueMissing")
    guest.get_by_label("Условия записи").check()
    expect(guest.get_by_label("Согласие на аналитику")).not_to_be_checked()
    with guest.expect_response(lambda response: response.url.endswith("/bookings")) as confirmed:
        guest.get_by_role("button", name="Подтвердить запись").click()
    guest_ids = confirmed.value.json()["data"]
    expect(guest.get_by_role("heading", name="Запись подтверждена")).to_be_visible()

    buyer = browser.new_page(viewport={"width": 1440, "height": 900})
    buyer.on("pageerror", lambda error: errors.append(str(error)))
    buyer.context.route("https://checkout.example.test/**",
                        lambda route: route.fulfill(status=200, body="Тестовый платёжный провайдер"))
    buyer.goto(args.origin + fixture["payment"]["path"])
    group(buyer, "Пилатес с предоплатой", "11:00")
    contacts(buyer, "+79021230122")
    buyer.get_by_label("Условия записи").check()
    buyer.get_by_role("button", name="Звонок", exact=True).click()
    buyer.get_by_role("button", name="Проверить", exact=True).click()
    expect(buyer.get_by_label("Условия записи")).to_be_checked()

    with buyer.expect_response(lambda response: response.url.endswith("/bookings")) as booked:
        buyer.get_by_role("button", name=re.compile("Перейти к предоплате")).click()
    pending = booked.value.json()["data"]
    assert pending["status"] == "pending" and pending["booking_ids"] is None
    status_path = "/payments/status/" + pending["payment_reference"]
    with buyer.expect_popup() as provider:
        buyer.get_by_role("link", name="Перейти к оплате").click()
    provider.value.wait_for_load_state()
    provider.value.goto(args.origin + status_path)
    expect(provider.value.get_by_role("heading", name="Ожидаем подтверждения оплаты")).to_be_visible()
    expect(provider.value.get_by_role("link", name="Вернуться к форме записи")).to_have_attribute(
        "href", fixture["payment"]["path"]
    )
    buyer.get_by_role("button", name="Проверить оплату").click()
    expect(buyer.get_by_role("heading", name="Ожидаем подтверждения оплаты")).to_be_visible()

    fixture_file = args.work / ("fixture-" + pending["payment_reference"] + ".json")
    payment = json.loads(fixture_file.read_text())
    payment["status"] = "succeeded"
    fixture_file.write_text(json.dumps(payment))
    assert buyer.request.post(args.origin + fixture["webhook"], data={
        "type": "notification", "event": "payment.succeeded", "object": payment
    }).ok
    expect(buyer.get_by_role("heading", name="Ожидаем подтверждения оплаты")).to_be_visible()
    for _ in range(20):
        if buyer.request.get(args.origin + status_path).json()["data"]["status"] == "succeeded":
            break
        buyer.wait_for_timeout(250)
    buyer.get_by_role("button", name="Проверить оплату").click()
    expect(buyer.get_by_role("heading", name="Запись подтверждена")).to_be_visible()
    buyer.get_by_role("button", name="Мои записи").last.click()
    expect(buyer.get_by_text("Мест: 2", exact=True)).to_be_visible()
    assert not errors, errors
    print(json.dumps({"guest_booking_ids": guest_ids, "payment": "succeeded",
                      "screens": ["390×844", "1440×900"]}, ensure_ascii=False))
