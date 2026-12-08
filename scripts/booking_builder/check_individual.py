"""Check the individual scenario editor and booking on a local Chromium stand."""
import secrets
import argparse
from base64 import b64decode
import json
from pathlib import Path
import re
from time import sleep
from urllib.parse import urlparse

from select_field import choose
from playwright.sync_api import expect, sync_playwright

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("work", type=Path)
parser.add_argument("origin")
args = parser.parse_args()
address = urlparse(args.origin)
if address.scheme != "http" or address.hostname not in {"127.0.0.1", "localhost"}:
    parser.error("Use a local acceptance server.")
data = json.loads((args.work / "fixture.json").read_text())
editor = args.origin + f"/admin/organizations/{data['org']}/online-booking"
public = args.origin + f"/public/{data['slug']}/f/"


def heading(page, text):
    return page.get_by_role("heading", name=text, exact=True)


def button(page, text):
    return page.get_by_role("button", name=text)


def save(page):
    button(page, "Сохранить черновик").click()
    expect(page.get_by_role("status").filter(has_text="Черновик сохранён")).to_be_visible()


def step_order(page):
    return page.locator("#individual-booking-steps > li").evaluate_all(
        "rows => rows.map(row => row.dataset.step)"
    )


def open_week(page):
    button(page, "Следующая неделя").click()
    expect(page.locator(".booking-week-header")).to_be_visible()


with sync_playwright() as playwright:
    browser = playwright.chromium.launch()
    page = browser.new_page(viewport={"width": 1440, "height": 900})
    errors = []
    page.on("pageerror", lambda error: errors.append(str(error)))
    mail = args.work / "owner-code"
    mail.unlink(missing_ok=True)
    page.goto(args.origin + "/admin/register")
    page.get_by_label("Почта").fill("stage5-owner@example.test")
    button(page, "Получить код").click()
    expect(page.get_by_label("Код подтверждения")).to_be_visible()
    for _ in range(100):
        if mail.exists():
            break
        sleep(0.1)
    page.get_by_label("Код подтверждения").fill(re.search(r"\b\d{6}\b", mail.read_text()).group())
    page.get_by_role("button", name="Далее", exact=True).click()
    page.get_by_label("Новый пароль").fill(secrets.token_urlsafe(24))
    page.locator("form[action='/admin/verify'] button").first.click()

    page.goto(editor + f"?form={data['form']}")
    expect(page.locator(".phx-connected")).to_be_visible()
    assert step_order(page) == ["time", "service", "performer"]
    page.locator("#publication-order-performer [data-step-grip]").press("Alt+ArrowUp")
    expect(page.locator("#individual-booking-steps li").nth(1)).to_have_attribute("data-step", "performer")
    page.locator("#publication-step-performer summary").click()
    page.get_by_label("Выберите специалиста", exact=True).fill("Ваш тренер")
    choose(page, "settings[individual][format]", "short")
    expect(page.locator("#individual-booking-steps li").first).to_have_attribute("data-step", "service")
    expect(page.locator("#individual-booking-steps [data-step-grip]")).to_have_count(0)
    save(page)
    choose(page, "settings[individual][format]", "steps")
    expect(page.locator("#individual-booking-steps li").first).to_have_attribute("data-step", "time")
    assert step_order(page) == ["time", "performer", "service"]
    choose(page, "settings[form_type]", "classic")
    expect(page.get_by_text("Клиент начинает с услуги или специалиста", exact=False)).to_be_visible()
    save(page)
    choose(page, "settings[form_type]", "custom")
    expect(page.get_by_label("Выберите специалиста", exact=True)).to_have_value("Ваш тренер")
    save(page)
    page.get_by_role("link", name="Предпросмотр сохранённого черновика").click()
    frame = page.frame_locator(".publication-preview-device iframe")
    button(frame, re.compile("Арбат")).click()
    expect(heading(frame, "Найдите время")).to_be_visible()
    open_week(frame)
    button(frame, "10:00").click()
    expect(heading(frame, "Ваш тренер")).to_be_visible()

    page.locator("summary").filter(has_text="Создать форму").click()
    expect(page.get_by_text("Какую форму записи создать?")).to_be_visible()
    page.get_by_role("radio", name=re.compile("Настраиваемая форма")).check()
    button(page, "Продолжить").click()
    page.get_by_label("Название формы").fill("Черновик Chromium")
    page.get_by_label("Путь после /f/").fill("browser-draft")
    button(page, "Создать черновик").click()
    expect(page.get_by_role("link", name="Черновик Chromium")).to_be_visible()
    assert page.request.get(public + "browser-draft").status == 404

    page.set_viewport_size({"width": 390, "height": 844})
    page.goto(public + "time-first")
    button(page, re.compile("Арбат")).click()
    expect(heading(page, "Найдите время")).to_be_visible()
    open_week(page)
    button(page, "10:00").click()
    expect(heading(page, "Выберите тренировку")).to_be_visible()
    expect(button(page, re.compile("^Длинная тренировка"))).to_have_count(0)
    button(page, re.compile("^Pilates")).click()
    expect(heading(page, "Выберите тренера")).to_be_visible()
    button(page, re.compile("^Анна")).click()
    expect(heading(page, "Проверьте запись")).to_be_visible()
    page.get_by_label("Имя").fill("Проверка конструктора")
    page.get_by_label("Телефон").fill("+79990002231")
    page.get_by_label("Комментарий").fill("После выбора другого времени")
    button(page, "Изменить услугу").click()
    button(page, re.compile("^Длинная тренировка")).click()
    expect(page.get_by_text("Выбранные условия несовместимы", exact=False)).to_be_visible()
    expect(button(page, "10:00")).to_have_count(0)
    button(page, "12:15").click()
    expect(page.get_by_label("Имя")).to_have_value("Проверка конструктора")
    expect(page.get_by_label("Телефон")).to_have_value("+79990002231")
    expect(page.get_by_label("Комментарий")).to_have_value("После выбора другого времени")
    expect(page.locator(".booking-summary")).to_contain_text("60 мин")
    button(page, "Подтвердить запись").click()
    expect(heading(page, "Запись подтверждена")).to_be_visible()
    visit = int(re.search(r"\d+", page.get_by_text("Номер записи:").inner_text()).group())
    assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")

    tiles = "https://tile.openstreetmap.org/**"
    pixel = b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGN49f4ZAAWGAsAWe5PjAAAAAElFTkSuQmCC")
    page.route(tiles, lambda route: route.fulfill(content_type="image/png", body=pixel))
    page.goto(public + "menu")
    button(page, "Карта").click()
    expect(page.locator(".booking-map-marker")).to_have_count(2)
    expect(page.get_by_role("link", name="© OpenStreetMap")).to_be_visible()
    button(page, re.compile("Арбат")).click()
    expect(button(page, "Выберите специалиста")).to_be_visible()

    page.unroute(tiles)
    page.route(tiles, lambda route: route.abort())
    page.goto(public + "menu")
    button(page, "Карта").click()
    expect(page.get_by_text("Не удалось загрузить карту.", exact=False)).to_be_visible()
    button(page, re.compile("Арбат")).click()
    button(page, "Выберите специалиста").click()
    expect(button(page, re.compile("^Анна"))).to_contain_text("Тренер")
    expect(button(page, re.compile("10:15"))).to_be_visible()
    expect(button(page, "Любой специалист")).to_be_visible()
    button(page, "Любой специалист").click()
    menu = page.locator("[data-booking-stage]")
    expect(menu).to_contain_text("Любой специалист")
    page.goto(public + f"menu/l/anna?performer_id={data['ira']}")
    expect(menu).to_contain_text("Анна")
    expect(button(page, "Выберите специалиста")).to_have_count(0)
    expect(button(page, "Изменить адрес")).to_have_count(0)
    assert not errors, errors
    print(json.dumps({"visit": visit, "version": data["version"], "page_errors": errors}))
    browser.close()
