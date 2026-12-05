"""Browser acceptance for the appearance editor and shared booking renderer."""
import secrets
import argparse
import json
import re
import subprocess
import time
from pathlib import Path
from urllib.parse import urlparse

from playwright.sync_api import expect, sync_playwright

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("work", type=Path)
parser.add_argument("origin")
parser.add_argument("--published", action="store_true")
args = parser.parse_args()
address = urlparse(args.origin)
if address.scheme != "http" or address.hostname not in {"127.0.0.1", "localhost"}:
    parser.error("Use a local acceptance server.")
fixture = json.loads((args.work / "fixture.json").read_text())
editor = args.origin + f"/admin/organizations/{fixture['org']}/online-booking?form={fixture['form']}"
public = args.origin + fixture["path"]

def contact(view, by_service=False):
    if by_service:
        view.get_by_role("button", name="Выбрать услугу").click()
        view.get_by_role("button", name=re.compile(r"^Pilates")).click()
        view.get_by_role("button", name="Любой специалист").click()
    else:
        view.get_by_role("button", name="Выбрать специалиста").click()
        info = view.get_by_role("button", name="Подробнее о специалисте Анна")
        info.focus()
        info.press("Enter")
        expect(view.get_by_role("dialog")).to_contain_text("Персональный тренер")
        view.get_by_role("dialog").press("Escape")
        expect(info).to_be_focused()
        view.get_by_role("button", name=re.compile(r"^Анна")).click()
        info = view.get_by_role("button", name="Подробнее об услуге Pilates")
        info.click()
        expect(view.get_by_role("dialog")).to_contain_text("Занятие на реформере")
        view.get_by_role("dialog").press("Escape")
        view.get_by_role("button", name=re.compile(r"^Pilates")).click()

    view.get_by_role("button", name="Следующая неделя").click()
    view.get_by_role("button", name=re.compile(r"^10:00")).click()
    expect(view.get_by_role("heading", name="Проверьте запись")).to_be_visible()
    view.get_by_label("Имя").fill("Проверка оформления")
    view.get_by_label("Телефон").fill("+79990002211")
    view.get_by_label("Комментарий").fill("Контакты после возврата")

with sync_playwright() as playwright:
    browser = playwright.chromium.launch()
    session = args.work / "browser-session.json"
    context = browser.new_context(
        viewport={"width": 1440, "height": 900},
        storage_state=str(session) if session.exists() and not args.published else None,
    )
    page = context.new_page()
    errors = []
    page.on("pageerror", lambda error: errors.append(str(error)))
    interrupt = {"enabled": False, "observed": False}

    def watch_upload(socket):
        upstream = socket.connect_to_server()

        def forward(message):
            if interrupt["enabled"] and isinstance(message, bytes):
                interrupt["enabled"] = False
                interrupt["observed"] = True
                upstream.close()
                socket.close()
            else:
                upstream.send(message)

        socket.on_message(forward)

    if not args.published:
        page.route_web_socket("**/work-live/websocket*", watch_upload)
    if args.published:
        for mode, width in [("", 1440), ("", 390), ("inline", 340), ("modal", 480)]:
            page.set_viewport_size({"width": width, "height": 844})
            page.goto(public + (f"?embed={mode}" if mode else ""))
            expect(page.locator(".booking-photo-band img")).to_be_visible()
            expect(page.locator(".booking-photo-cover img")).to_be_visible()
            assert page.locator(".booking-photo-band img").evaluate("(el) => el.decode().then(() => el.naturalWidth)")
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
            page.screenshot(path=args.work / f"published-{width}.png")
        page.route("**/booking-media/**", lambda route: route.fulfill(status=404, body=""))
        page.reload()
        expect(page.locator(".booking-photo-band img")).to_be_hidden()
        assert page.locator(".booking-photo-band").evaluate("(el) => el.clientHeight") == 48
        contact(page, by_service=True)
        page.get_by_role("button", name="Подтвердить запись").click()
        expect(page.get_by_role("heading", name="Запись подтверждена")).to_be_visible()
        print(page.get_by_text("Номер записи:").inner_text())
    else:
        files = {}
        for kind, color in [("background", "tomato-navy"), ("cover", "gold-darkgreen"), ("replacement", "skyblue-purple")]:
            files[kind] = args.work / (kind + ".jpg")
            subprocess.run(["convert", "-size", "1600x900", f"gradient:{color}", str(files[kind])], check=True)

        if not session.exists():
            mail = args.work / "owner-code"
            mail.unlink(missing_ok=True)
            page.goto(args.origin + "/admin/register")
            page.get_by_label("Почта").fill("stage3-owner@example.test")
            page.get_by_role("button", name="Получить код").click()
            expect(page.get_by_label("Код подтверждения")).to_be_visible()
            for _ in range(100):
                if mail.exists():
                    break
                time.sleep(.1)
            page.get_by_label("Код подтверждения").fill(re.search(r"\b\d{6}\b", mail.read_text()).group())
            page.get_by_role("button", name="Далее", exact=True).click()
            page.get_by_label("Новый пароль").fill(secrets.token_urlsafe(24))
            page.locator("form[action='/admin/verify'] button[type=submit], form[action='/admin/verify'] button").first.click()
            page.wait_for_url("**/admin/**")
            context.storage_state(path=session)
            session.chmod(0o600)
        page.goto(editor + "&tab=theme")
        expect(page.locator(".phx-connected")).to_be_visible(timeout=12000)

        def upload(kind, source):
            page.locator(f"#publication-upload-{kind} input").set_input_files(source)

        def crop():
            return page.locator("#publication-crop")

        def apply():
            crop().get_by_role("button", name="Применить").click()
            expect(crop()).to_have_count(0)

        for kind in ("background", "cover"):
            upload(kind, files[kind])
            expect(crop()).to_be_visible()
            apply()

        page.get_by_role("button", name="Сохранить черновик").click()
        expect(page.get_by_role("status").filter(has_text="Черновик сохранён")).to_be_visible()
        saved = page.locator(".publication-crop-sample img").first.get_attribute("src")
        upload("background", {"name": "broken.jpg", "mimeType": "image/jpeg", "buffer": b"invalid"})
        expect(page.get_by_role("status").filter(has_text="Выберите JPEG")).to_be_visible()
        expect(page.locator(".publication-crop-sample img").first).to_have_attribute("src", saved)
        upload("background", files["replacement"])
        expect(crop()).to_be_visible()
        narrow = crop().locator('input[name="crop[narrow][x]"]')
        narrow.focus()
        narrow.press("End")
        expect(crop().locator(".booking-embedded picture")).to_have_attribute("style", re.compile("--narrow-x:100%"))
        apply()
        page.get_by_role("button", name="Сохранить черновик").click()
        expect(page.get_by_role("status").filter(has_text="Черновик сохранён")).to_be_visible()
        expect(page.locator(".publication-crop-sample img").first).not_to_have_attribute("src", saved)

        saved_replacement = page.locator(".publication-crop-sample img").first.get_attribute("src")
        interrupt["enabled"] = True
        upload("background", files["background"])
        for _ in range(50):
            if interrupt["observed"]:
                break
            page.wait_for_timeout(100)
        assert interrupt["observed"], "The upload connection was not interrupted."
        page.reload()
        expect(page.locator(".phx-connected")).to_be_visible(timeout=12000)
        expect(page.locator(".publication-crop-sample img").first).to_have_attribute("src", saved_replacement)

        page.get_by_role("link", name="Предпросмотр", exact=True).click()
        frame = page.frame_locator(".publication-preview-device iframe")
        expect(frame.get_by_text("Предпросмотр · запись не создаётся")).to_be_visible()
        for kind, width in [("desktop", 1280), ("phone", 390), ("inline", 340), ("modal", 480)]:
            page.locator("select[name=container]").select_option(kind)
            expect(page.locator(".publication-preview-device iframe")).to_have_css("width", f"{width}px")
            expect(frame.locator(".booking-photo-band img")).to_be_visible()
            assert frame.locator("html").evaluate("(el) => el.clientWidth") == width
            assert frame.locator(".booking-photo-band img").evaluate("(el) => el.decode().then(() => el.naturalWidth)")
            page.locator(".publication-preview-scroll").screenshot(path=args.work / f"preview-{width}.png")

        page.locator("select[name=example]").select_option("empty")
        expect(frame.locator("#public-booking")).to_have_attribute("data-preview", re.compile("empty"))
        frame.get_by_role("button", name="Выбрать услугу").click()
        frame.get_by_role("button", name=re.compile(r"^Pilates")).click()
        frame.get_by_role("button", name="Любой специалист").click()
        expect(frame.get_by_text("На этой неделе свободного времени нет.")).to_be_visible()

        requests = []
        page.on("request", lambda request: requests.append(request.url) if request.method == "POST" else None)
        page.locator("select[name=example]").select_option("conflict")
        expect(frame.locator("#public-booking")).to_have_attribute("data-preview", re.compile("conflict"))
        contact(frame)
        frame.get_by_role("button", name="Подтвердить запись").click()
        expect(frame.get_by_role("heading", name="Выберите дату и время")).to_be_visible()
        frame.get_by_role("button", name=re.compile(r"^11:00")).click()
        expect(frame.get_by_label("Комментарий")).to_have_value("Контакты после возврата")
        frame.get_by_role("button", name="Подтвердить запись").click()
        expect(frame.get_by_role("heading", name="Демонстрационная запись подтверждена")).to_be_visible()

        page.locator("select[name=example]").select_option("payment")
        expect(frame.locator("#public-booking")).to_have_attribute("data-preview", re.compile("payment"))
        contact(frame, by_service=True)
        frame.get_by_role("button", name="Подтвердить запись").click()
        expect(frame.get_by_role("heading", name="Предоплата")).to_be_visible()
        frame.get_by_role("button", name="Проверить оплату").click()
        expect(frame.get_by_role("heading", name="Демонстрационная запись подтверждена")).to_be_visible()
        assert not requests, requests
        print("Four containers, two paths, failed and interrupted replacements, empty schedule, conflict and simulated payment passed.")

    assert not errors, errors
