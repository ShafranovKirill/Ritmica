"""Browser acceptance for public address release on the loopback HTTPS fixture."""
import secrets
import argparse
import hashlib
import json
import os
import re
import subprocess
import time
from base64 import b64encode
from pathlib import Path
from urllib.parse import urlparse

from select_field import choose
from playwright.sync_api import expect, sync_playwright

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("work", type=Path)
parser.add_argument("--reuse-visit", action="store_true", help="Continue a run that already confirmed the fixture visit.")
parser.add_argument("--channels", action="store_true", help="Check locale, placement and consented events.")
args = parser.parse_args()
fixture = json.loads((args.work / "release-fixture.json").read_text())
org = fixture["organization"]
classic = fixture["forms"]["classic"]
classes = fixture["forms"]["classes"]
platform = "https://platform.booking.test"
line = "https://line.booking.test"
moved = "https://moved.booking.test"
allowed = "https://embed.partner.test"
denied = "https://denied.partner.test"

# Pin the local fixture certificate in Chromium. HTTP checks below validate the
# hostname and the full chain through the fixture CA.
pubkey = subprocess.check_output(["openssl", "x509", "-in", args.work / "site.pem", "-pubkey", "-noout"])
spki = subprocess.check_output(["openssl", "pkey", "-pubin", "-outform", "DER"], input=pubkey)
pin = b64encode(hashlib.sha256(spki).digest()).decode()


def https(url, status=200):
    host = urlparse(url).hostname
    output = subprocess.check_output([
        "curl", "--silent", "--show-error", "--noproxy", "*",
        "--cacert", str(args.work / "ca.pem"), "--resolve", f"{host}:443:127.0.0.1",
        "--write-out", "\n%{http_code}", url,
    ])
    body, result = output.rsplit(b"\n", 1)
    assert int(result) == status, (url, status, result)
    return body


def sign_in(page, area, email):
    session = args.work / "browser-session.json"
    mailbox = args.work / email
    mailbox.unlink(missing_ok=True)
    page.goto(f"{platform}/{area}")
    if not urlparse(page.url).path.endswith("/sign-in"):
        return
    page.goto(f"{platform}/{area}/register")
    page.get_by_label("Почта").fill(email)
    page.get_by_role("button", name="Получить код").click()
    code = page.get_by_label("Код подтверждения")
    expect(code).to_be_visible()
    for _ in range(100):
        if mailbox.exists():
            break
        time.sleep(0.1)
    code.fill(re.search(r"\b\d{6}\b", mailbox.read_text()).group())
    page.get_by_role("button", name="Далее", exact=True).click()
    page.get_by_label("Новый пароль").fill(secrets.token_urlsafe(24))
    page.locator(f"form[action='/{area}/verify'] button").first.click()
    expect(page).not_to_have_url(re.compile(r"/sign-in"))
    session.touch(mode=0o600)
    page.context.storage_state(path=session)


def config(view):
    return json.loads(view.locator("#public-booking").get_attribute("data-config"))


def embed_code(page, form, mode):
    page.goto(f"{platform}/admin/organizations/{org}/online-booking?form={form}&tab=links")
    expect(page.locator(".phx-connected")).to_be_visible()
    choose(page, "embed", mode)
    field = page.locator("#publication-code")
    expect(field).to_contain_text("embed=" + mode)
    return field.input_value()


def widget_body(page, index):
    return page.locator("[data-ritmica-booking]").nth(index).frame_locator("iframe")


with sync_playwright() as playwright:
    desktop_vars = {"XDG_CURRENT_DESKTOP", "DESKTOP_SESSION", "KDE_FULL_SESSION",
                    "KDE_SESSION_VERSION", "GNOME_DESKTOP_SESSION_ID"}
    browser_env = {
        key: value for key, value in os.environ.items()
        if key not in desktop_vars and not key.lower().endswith("_proxy")
    }
    browser = playwright.chromium.launch(args=[
        "--proxy-server=direct://",
        "--host-resolver-rules=MAP *.booking.test 127.0.0.1, MAP *.partner.test 127.0.0.1",
        f"--ignore-certificate-errors-spki-list={pin}",
    ], env=browser_env)
    session = args.work / "browser-session.json"
    context = browser.new_context(
        viewport={"width": 390, "height": 844},
        storage_state=str(session) if session.exists() else None,
    )
    context.set_default_timeout(10000)
    studio = context.new_page()
    sign_in(studio, "admin", "stage4-owner@example.test")
    snippets = [
        embed_code(studio, classic["id"], "modal"),
        embed_code(studio, classes["id"], "modal"),
        embed_code(studio, classic["id"], "inline"),
    ]
    (args.work / "web" / "widget.html").write_text("<!doctype html><meta charset=utf-8>" + "\n".join(snippets))

    if args.channels:
        embed_code(studio, classic["id"], "modal")
        choose(studio, "corner", "top-left")
        choose(studio, "panel", "left")
        choose(studio, "language", "en")
        choose(studio, "source", "maps")
        snippet = studio.locator("#publication-code")
        expect(snippet).to_contain_text('data-ritmica-panel="left"')
        expect(snippet).to_contain_text("source=maps")
        expect(snippet).to_contain_text("lang=en")
        assert 'data-ritmica-corner="top-left"' in snippet.input_value()
        choose(studio, "trigger", "custom")
        expect(snippet).to_contain_text('data-ritmica-style="custom"')
        markup = snippet.input_value()
        button = re.search(r'<button[^>]+data-ritmica-open="[^"]+">.*?</button>', markup).group()
        # The host can move the trigger outside the generated container.
        button = button.replace("Book now", "Book from the site")
        (args.work / "web" / "channels.html").write_text(
            "<!doctype html><meta charset=utf-8>" + button +
            re.sub(r'<button[^>]+data-ritmica-open="[^"]+">.*?</button>', "", markup, count=1)
        )

    assert json.loads(https(line + "/"))["data"]["version"] == classic["versions"]["B"]
    assert json.loads(https(line + "/f/classes"))["data"]["form_id"] == classes["id"]
    assert json.loads(https(line + "/form"))["data"]["form_type"] == "legacy"
    assert json.loads(https(platform + "/public/line/form"))["data"]["form_type"] == "legacy"
    other_catalog = json.loads(https("https://other.booking.test/"))["data"]["catalog"]
    assert other_catalog["slug"] == "other"

    for path in ["/public/other/form", "/public/other/form/catalog", fixture["private_asset"]]:
        https(line + path, 404)
    service = other_catalog["offerings"][0]["service"]["id"]
    https(line + f"/f/classic/availability?branch_id={fixture['other_branch']}&service_id={service}&date={fixture['day']}", 404)

    guest = context.new_page()
    guest.goto(line + "/")
    asset_b = guest.locator(".booking-photo-band img").get_attribute("src")
    if args.channels and not args.reuse_visit:
        channels = context.new_page()
        channels.goto(allowed + "/channels.html")
        channels.evaluate("""() => {
            window.bookingResults = [];
            document.addEventListener("ritmica:booking-confirmed", event => bookingResults.push(event.detail));
        }""")
        open_button = channels.get_by_role("button", name="Book from the site")
        open_button.press("Enter")
        frame = widget_body(channels, 0)
        expect(frame.locator("html")).to_have_attribute("lang", "en")
        expect(frame.get_by_role("heading", name="How would you like to start?")).to_be_visible()
        for width, height in [(320, 650), (390, 844), (1280, 850), (1440, 900)]:
            channels.set_viewport_size({"width": width, "height": height})
            frame.locator("html").evaluate("(html) => html.style.zoom = '2'")
            assert frame.locator("html").evaluate("(html) => html.scrollWidth <= html.clientWidth"), width
            frame.locator("html").evaluate("(html) => html.style.zoom = ''")
        frame.get_by_role("button", name="Choose a service").click()
        frame.get_by_role("button", name=re.compile(r"^Reformer session")).click()
        frame.get_by_role("button", name="Any specialist").click()
        frame.get_by_role("button", name="Next week").click()
        frame.get_by_role("button", name=re.compile(r"^10:00")).click()
        frame.get_by_label("Name").fill("Channel guest")
        frame.get_by_role("heading", level=1).get_by_role("button").press("Enter")
        expect(frame.get_by_role("dialog")).to_contain_text("Арбат, 12")
        frame.get_by_role("button", name="Close", exact=True).press("Escape")
        expect(frame.get_by_role("dialog")).to_be_hidden()
        expect(frame.get_by_role("heading", level=1).get_by_role("button")).to_be_focused()
        expect(frame.get_by_label("Name")).to_have_value("Channel guest")
        channels.once("dialog", lambda dialog: dialog.dismiss())
        with channels.expect_event("dialog") as close_prompt:
            frame.get_by_label("Name").press("Escape")
        assert close_prompt.value.message == "Close without booking?"
        expect(channels.locator("[data-ritmica-booking] dialog")).to_be_visible()
        frame.get_by_label("Phone").fill("+79990002244")
        frame.get_by_label("Статистика").check()
        frame.get_by_role("button", name="Confirm booking").click()
        expect(frame.get_by_role("heading", name="Booking confirmed")).to_be_visible()
        channels.wait_for_function("window.bookingResults.length === 1")
        result = channels.evaluate("window.bookingResults[0]")
        assert set(result) == {"form_id", "version_id", "result_key"}
        assert result["form_id"] == classic["id"]
        assert result["version_id"] == classic["versions"]["B"]
        assert re.fullmatch(r"[a-f0-9]{64}", result["result_key"])
        print(frame.get_by_text("Booking number:").inner_text())
        studio.reload()
        funnel = studio.locator("#publication-funnel")
        funnel.locator("summary").click()
        expect(funnel.get_by_role("row").filter(has_text="Подтверждена индивидуальная запись")).to_contain_text("maps")
    elif not args.reuse_visit:
        guest.get_by_role("button", name="Выбрать услугу").click()
        guest.get_by_role("button", name=re.compile(r"^Pilates")).click()
        guest.get_by_role("button", name="Любой специалист").click()
        guest.get_by_role("button", name="Следующая неделя").click()
        guest.get_by_role("button", name=re.compile(r"^10:00")).click()
        expect(guest.get_by_text("Арбат, 12", exact=True)).to_be_visible()
        guest.get_by_label("Имя").fill("Гость проверки выпуска")
        guest.get_by_label("Телефон").fill("+79990002244")
        guest.get_by_role("button", name="Подтвердить запись").click()
        expect(guest.get_by_role("heading", name="Запись подтверждена")).to_be_visible()
        print(guest.get_by_text("Номер записи:").inner_text())

    parent = context.new_page()
    parent.goto(allowed)
    inline = parent.frame_locator("body > iframe")
    expect(inline.get_by_role("button", name="Выбрать услугу")).to_be_visible()
    for i, form in enumerate([classic, classes]):
        widget = parent.locator("[data-ritmica-booking]").nth(i)
        trigger = widget.get_by_role("button", name="Записаться")
        trigger.press("Enter")
        frame = widget_body(parent, i)
        action = frame.get_by_role("button", name="Выбрать услугу")
        expect(action).to_be_visible()
        assert config(frame)["form_id"] == form["id"]
        action.press("Escape")
        expect(widget.locator("dialog")).to_be_hidden()
        expect(trigger).to_be_focused()

    with parent.expect_response(lambda response: response.url == line + "/f/classic?embed=inline"):
        parent.goto(denied)
    parent.locator("[data-ritmica-booking]").first.get_by_role("button", name="Записаться").click()
    expect(widget_body(parent, 0).locator("#public-booking")).to_have_count(0)
    expect(parent.get_by_role("link", name="Открыть форму записи").first).to_have_attribute("href", line + "/f/classic")

    studio.goto(f"{platform}/admin/organizations/{org}/online-booking/release?form={classic['id']}")
    expect(studio.locator(".phx-connected")).to_be_visible()
    studio.locator(f"[phx-click=version-preview][phx-value-id='{classic['versions']['A']}']").click()
    studio.get_by_role("button", name="Вернуть эту версию").click()
    studio.get_by_role("button", name="Вернуть версию", exact=True).click()
    expect(studio.get_by_text("Версия восстановлена.")).to_be_visible()
    guest.goto(line + "/f/classic")
    assert config(guest)["version"] == classic["versions"]["A"]
    asset = guest.locator(".booking-photo-band img").get_attribute("src")
    assert asset != asset_b
    assert https(line + asset)[8:12] == b"WEBP"
    parent.goto(allowed)
    assert config(parent.frame_locator("body > iframe"))["version"] == classic["versions"]["A"]
    parent.locator("[data-ritmica-booking]").first.get_by_role("button", name="Записаться").click()
    assert config(widget_body(parent, 0))["version"] == classic["versions"]["A"]

    operator = context.new_page()
    sign_in(operator, "operator", "stage4-operator@example.test")
    operator.goto(f"{platform}/operator/organizations/{org}?tab=site")
    operator.locator("#operator-change-domain").click()
    operator.locator("#operator-domain input[name=host]").fill("moved")
    operator.locator("#operator-domain button").click()
    expect(operator.locator("#operator-domain")).to_have_count(0)
    studio.reload()
    expect(studio.locator("#site-published-url")).to_have_value(moved + "/f/classic")
    for host in [line, moved]:
        assert json.loads(https(host + f"/f/classic?branch_id={fixture['branch']}"))["data"]["version"] == classic["versions"]["A"]

    studio.locator("[data-open-admin-dialog=publication-withdraw]").click()
    studio.get_by_role("dialog").get_by_role("button", name="Снять с публикации").click()
    expect(studio.get_by_text("Форма снята с публикации.")).to_be_visible()
    for host in [line, moved]:
        https(host + "/", 404)
        https(host + "/f/classic", 404)
        https(host + "/f/classes")
        https(host + "/form")
    print("HTTPS, independent popups, browser CSP, rollback, host change and withdrawal verified.")
