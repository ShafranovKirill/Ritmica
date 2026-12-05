import argparse
import json
from datetime import datetime, timedelta
from urllib.parse import urlencode
from urllib.request import Request, urlopen

from playwright.sync_api import expect, sync_playwright

parser = argparse.ArgumentParser(description="Check both guest booking paths in Chromium")
parser.add_argument("fixture", type=argparse.FileType())
parser.add_argument("node", help="Local app URL")
parser.add_argument("--other-node", help="Second instance writing to the same database")
args = parser.parse_args()
origins = [args.node, args.other_node or args.node]
if any(not origin.startswith(("http://127.0.0.1:", "http://localhost:")) for origin in origins):
    parser.error("Use a local browser sandbox")
data = json.load(args.fixture)
path = "/public/" + data["slug"] + "/f/classic"
url, writer_url = [origin.rstrip("/") + path for origin in origins]
branch = {"branch_id": data["branch"]}
pair = {**branch, "performer_id": data["anna"], "service_id": data["service"]}
deep = url + "?" + urlencode({**pair, "starts_at": data["timestamp"]})

def api(path, payload=None, key=None, base=url):
    headers = {"Accept": "application/json"}
    if payload is not None:
        headers.update({"Content-Type": "application/json", "Idempotency-Key": key})
    with urlopen(Request(base + path, data=json.dumps(payload).encode() if payload is not None else None, headers=headers)) as response:
        return json.load(response)["data"]

def go(page, params=None):
    page.goto(url + ("?" + urlencode(params) if params else ""))
    expect(page.get_by_text("Загружаем услуги…")).to_have_count(0)

def next_week(page):
    page.get_by_role("button", name="Следующая неделя").click()
    expect(page.get_by_role("button", name="10:00", exact=False)).to_be_visible()

with sync_playwright() as playwright:
    browser = playwright.chromium.launch()
    page = browser.new_page(viewport={"width": 390, "height": 844})
    errors = []
    page.on("pageerror", lambda error: errors.append(str(error)))
    go(page, branch)
    expect(page.get_by_role("heading", name="С чего начать?")).to_be_visible()
    page.get_by_role("button", name="Выбрать специалиста").click()
    expect(page.get_by_text("Любой специалист", exact=True)).to_have_count(0)
    info = page.get_by_role("button", name="Подробнее о специалисте Анна")
    info.focus()
    page.keyboard.press("Enter")
    expect(page.get_by_role("dialog")).to_contain_text("Работает с мышечным напряжением")
    page.keyboard.press("Escape")
    expect(info).to_be_focused()
    page.get_by_role("button", name="Анна", exact=False).filter(has_text="Анна").first.click()
    expect(page.get_by_role("heading", name="Выберите услугу")).to_be_visible()
    info = page.get_by_role("button", name="Подробнее об услуге Массаж")
    info.click()
    expect(page.get_by_role("dialog")).to_contain_text("Расслабляющий массаж")
    page.keyboard.press("Escape")
    expect(info).to_be_focused()
    page.get_by_role("button", name="Массаж", exact=False).filter(has_text="Массаж").first.click()
    expect(page.get_by_text("На этой неделе свободного времени нет.")).to_be_visible()
    expect(page.locator(".booking-days button")).to_have_count(7)
    next_week(page)
    page.locator(".booking-days button").nth(1).click()
    expect(page.get_by_text("На эту дату свободного времени нет.")).to_be_visible()
    page.locator(".booking-days button").first.click()
    page.get_by_role("button", name="10:00", exact=True).click()
    expect(page.get_by_role("heading", name="Проверьте запись")).to_be_visible()
    expect(page.locator(".booking-summary")).to_contain_text("60 мин")
    page.get_by_label("Имя").fill("Клиент Chromium")
    page.get_by_label("Телефон").fill("123")
    page.get_by_role("button", name="Подтвердить запись").click()
    expect(page.get_by_label("Телефон")).to_be_focused()
    expect(page.get_by_label("Телефон")).to_have_attribute("aria-invalid", "true")
    page.get_by_label("Телефон").fill("+79991234561")
    page.get_by_label("Комментарий").fill("Оставить комментарий")
    quote = api("/availability?" + urlencode({**pair, "view": "time", "week_start": data["date"],
        "date": data["date"], "starts_at": data["timestamp"]}))["options"][0]
    selection = {**pair, "starts_at": quote["starts_at"], "offer_token": quote["offer_token"]}
    earlier = api("/bookings", {"name": "Другой гость", "phone": "+79991234562", "requests": [selection]}, "browser-race", writer_url)
    page.get_by_role("button", name="Подтвердить запись").click()
    expect(page.get_by_role("heading", name="Выберите дату и время")).to_be_visible()
    expect(page.get_by_role("button", name="10:00", exact=True)).to_have_count(0)
    page.get_by_role("button", name="12:00", exact=True).click()
    expect(page.get_by_label("Имя")).to_have_value("Клиент Chromium")
    expect(page.get_by_label("Телефон")).to_have_value("+79991234561")
    expect(page.get_by_label("Комментарий")).to_have_value("Оставить комментарий")

    replay_keys = []
    def lose_response_once(route):
        replay_keys.append(route.request.headers["idempotency-key"])
        if len(replay_keys) == 1:
            committed = route.fetch()
            assert committed.status == 200
            route.abort()
        else:
            route.continue_()
    page.route("**/bookings", lose_response_once)
    page.get_by_role("button", name="Подтвердить запись").click()
    expect(page.get_by_text("Не удалось выполнить действие. Повторите попытку.")).to_be_visible()
    page.get_by_role("button", name="Подтвердить запись").click()
    expect(page.get_by_role("heading", name="Запись подтверждена")).to_be_visible()
    assert len(set(replay_keys)) == 1
    print("browser conflict/replay", earlier, page.get_by_text("Номер записи:").inner_text())

    page.set_viewport_size({"width": 320, "height": 650})
    go(page, branch)
    page.get_by_role("button", name="Выбрать услугу").click()
    page.get_by_role("button", name="Массаж", exact=False).filter(has_text="Массаж").first.click()
    expect(page.locator(".booking-choice").first).to_contain_text("Любой специалист")
    page.get_by_role("button", name="Любой специалист").click()
    next_week(page)
    page.get_by_role("button", name="15:00", exact=False).click()
    expect(page.get_by_role("heading", name="Варианты на 15:00")).to_be_visible()
    expect(page.get_by_role("button", name="Ира", exact=False)).to_contain_text("75 мин")
    page.get_by_role("button", name="Ира", exact=False).click()
    expect(page.locator(".booking-summary")).to_contain_text("3 600")
    assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
    page.get_by_role("button", name="Изменить адрес").click()
    page.get_by_role("button", name="Сокол").click()
    expect(page.get_by_text("Адрес изменён.", exact=False)).to_be_visible()
    next_week(page)
    page.get_by_role("button", name="15:00", exact=False).click()
    expect(page.locator(".booking-summary")).to_contain_text("4 100")

    go(page, {**branch, "performer_id": data["anna"]})
    expect(page.get_by_role("heading", name="Выберите услугу")).to_be_visible()
    go(page, {**branch, "service_id": data["service"]})
    expect(page.get_by_role("heading", name="Выберите специалиста")).to_be_visible()
    free = dict(pair, starts_at=(datetime.fromisoformat(data["timestamp"]) + timedelta(hours=5)).isoformat())
    page.goto(url + "?" + urlencode(free))
    expect(page.get_by_role("heading", name="Проверьте запись")).to_be_visible()

    page.goto(deep)
    expect(page.get_by_text("Это время уже недоступно.", exact=False)).to_be_visible()
    expect(page.get_by_role("heading", name="Выберите дату и время")).to_be_visible()

    page.unroute("**/bookings")
    page.route("**/availability?**", lambda route: route.fulfill(status=503, json={"error": "temporarily_unavailable"}), times=1)
    go(page, pair)
    expect(page.get_by_role("alert")).to_have_text("Не удалось загрузить расписание.")
    expect(page.get_by_text("На этой неделе свободного времени нет.")).to_have_count(0)
    page.get_by_role("button", name="Повторить").click()
    expect(page.get_by_text("На этой неделе свободного времени нет.")).to_be_visible()

    page.set_viewport_size({"width": 1440, "height": 900})
    go(page, {**branch, "service_id": data["service"]})
    page.get_by_role("button", name="Ира", exact=False).filter(has_text="Ира").first.click()
    next_week(page)
    page.get_by_role("button", name="17:00", exact=True).click()
    expect(page.locator(".booking-summary")).to_contain_text("3 600")
    expect(page.locator(".booking-summary")).to_contain_text("75 мин")
    page.get_by_label("Имя").fill("Гость через услугу")
    page.get_by_label("Телефон").fill("+79991234563")
    page.get_by_role("button", name="Подтвердить запись").click()
    expect(page.get_by_role("heading", name="Запись подтверждена")).to_be_visible()
    print("direct performer", page.get_by_text("Номер записи:").inner_text())

    assert not errors, errors
    print("browser classic pass at 390px, 320px and 1440px")
    browser.close()
