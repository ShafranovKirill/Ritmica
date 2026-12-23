# Этап 8 · Кабинет и публикация

23.12.2026 · [Очередь](README.md) · [Карточка](08.md) · [ТЗ](../../docs/specs/booking-page-spec.md#settings) · код 962c5431 на c3d264fd

## Результат

- **15–16.** [Страница записи](../../lib/ritmica_web/live/publication/publication_live.html.heex) открывается в редакторе по умолчанию. При единственной явно привязанной форме выбирается она. У мастера скрыт выбор названия исполнителей. Словари и HEX хранятся в theme, общий публичный конфиг отдаёт terminology и button_ink. [Branding](../../lib/ritmica/publication/branding.ex) проверяет контраст иконок на белом, для кнопки проверяет максимум яркости на концах и минимум по всему переходу sRGB. Сброс сохраняет обложку. В [список публичных операций](../../scripts/boundaries/modules.txt) внесён headings/0.
- **17–18, 32.** [Редактор обложки](../../priv/static/workplace/publication.js) использует общий диалог и chooseFrame, обработка 400:237 идёт в фоновой задаче. Оригинал и координаты выдаются по правам формы. Профиль, адрес, работы локации и сотрудников, услуги и время остаются в общих карточках этапа 5. Исправлен список категорий при наличии услуг без категории.
- **20, 32.** [Предпросмотр](../../lib/ritmica_web/controllers/booking_preview_controller.ex) проверяет редактора и снимок, использует BookingCatalog.resolve и общую витрину. Время черновика не требует выдачи подписи. На живой странице подпись обязательна. Сохранение, согласование, точная ссылка, история и возврат используют действующий процесс выпуска. При снятии видны имя и адрес. Проверка предложения для индивидуальной формы с одной привязкой или настройками новой страницы не зависит от окон сегодня. Старые входы и меню сохраняются до переноса.

## Проверки

MIX_ENV=test POSTGRES_DB=ritmica_test POSTGRES_PORT=55439. Демо восстановлено healthy. Production не менялся.

- PROFILE=1 mix test test/channels test/scheduling/read_profile_test.exs test/scheduling/master_pro_test.exs test/shifts/pro_personal_schedule_test.exs --max-cases 1 --seed 47166. 132 теста без ошибок. По 15 SQL для 1 и 20 сотрудников, 5,82 и 33,67 мс. [Права, версия, пустой каталог, нет смен, совпадение конфигураций](../../test/channels/publication_workplace_test.exs). Для двух прежних проверок медиа добавлено предложение, иначе новая проверка блокировала выпуск. ImageMagick предупреждает об устаревании convert.
- RITMICA_BROWSER=1 mix test test/browser/public_booking_test.exs test/browser/staff_photo_test.exs --max-cases 1. Три теста без ошибок. [Chrome](../../test/browser/booking_editor.mjs) прошёл 320, 390, 768 и 1440 px, мобильный возврат фокуса, переключение устройства, выбор заголовков, загрузку вертикального файла, открытие исходника, Escape, HEX, ошибку градиента и сброс, выбор до оформления, сохранение. [Проверены](../../test/browser/public_booking_test.exs) неизменность выпущенной версии, число и состояние записей после снятия и возврата. Ошибку обработки проверяли серверными тестами медиа. Физический диктор отдельно не проверяли.
- mix format --check-formatted, mix compile --warnings-as-errors, elixir scripts/test_groups.exs matrix, node --check, git diff --cached --check, python3 scripts/check_docs.py. После регистрации headings/0 прошли mix run --no-start --no-compile scripts/boundaries.exs и mix xref graph --format cycles --fail-above 0. 840 модулей, 10 887 связей, 0 исключений и циклов.

Далее [этап 9](09.md). Для проверки новой витрины до переключения используется ?booking=1. Копируется рабочий адрес выпущенной версии. Не переключать общие и неоднозначные адреса без выбора владельца.
