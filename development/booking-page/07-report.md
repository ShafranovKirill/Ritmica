# Этап 7 · Каталог, детали и галереи

23.12.2026 · [Очередь](README.md) · [Карточка](07.md) · [ТЗ](../../docs/specs/booking-page-spec.md#client) · код 6f0ea73f на 838d7fad

## Результат

- **04, 14, 27.** [Переходы](../../priv/static/public-booking/visit.js) разделяют открытие сведений и запись. Из профиля без услуги открывается каталог сотрудника даже при единственной услуге. С парой доступен календарь выбранного человека. Смена сотрудника возвращает к витрине и сбрасывает зависимый выбор.
- **28.** [Полный каталог](../../priv/static/public-booking/catalog.js) использует общий поиск и SelectField. На сервере совмещены поиск и категория, по 12 услуг за запрос. Адрес хранит фильтры, история браузера хранит число порций, прокрутку и фокус. При возврате перечитываем порции и ищем карточку по ID, при исчезновении используем ближайшую позицию.
- **29.** [BookingCatalog](../../lib/ritmica/publication/booking_catalog.ex) возвращает terms в карточке. Исправлен расчёт условий в списке сотрудников для конкретной услуги. При нескольких услугах у человека раньше учитывались все. [Страницы](../../priv/static/public-booking/storefront.js) по Pen M03–08, M10, M12, D03–07, D09–10. Изменение условий требует явного подтверждения и повторного чтения. Для записи нужна свежая подпись.
- **30–31.** [FormController](../../lib/ritmica_web/controllers/form_controller.ex) при HTML-запросе с параметрами booking=1 и view открывает оболочку на том же пути. Данные сверяются через /catalog с view, текущей локацией, ID и версией. Галереи разделены, перед открытием работы повторно проверяется её ID в свежей подборке. Старые входы без booking=1 сохранены. После подтверждения визита очищаем параметры шага.

## Проверки

MIX_ENV=test POSTGRES_DB=ritmica_test POSTGRES_PORT=55439. Демо восстановлено healthy. Production не менялся.

- RITMICA_BROWSER=1 mix test test/browser/public_booking_test.exs --max-cases 1. Два теста прошли. [Chrome](../../test/browser/visit.mjs) и [проверка визитов в БД](../../test/browser/public_booking_test.exs). 320, 390, 768, 1440 px, 69 услуг из БД, 50 совпадений с повторяющимися названиями, остатки 38/26/14/2, пустой результат и сброс, повтор после сетевой ошибки, клавиатура и возврат фокуса. Профиль, пара после обновления и возврата, смена сотрудника после оформления, две подборки, листание, Escape. Проверены устаревший terms, неверные ID и чужая локация. Исчезновение работы при открытии и переполнение 4/19/7 с подстановкой ответа. Физический экранный диктор не проверялся.
- mix test test/channels test/scheduling/read_profile_test.exs test/scheduling/master_pro_test.exs test/shifts/pro_personal_schedule_test.exs --max-cases 1 --seed 47166. 130 тестов без ошибок после исправления выбора услуги в новом тесте. [Серверные примеры](../../test/channels/public_branch_paths_test.exs) включают фактическое изменение цены, отзыв предложения, галереи и изоляцию локаций. В первом прогоне PROFILE=1 для view=starts по 15 SQL для 1 и 20 сотрудников, 6,12 и 35,05 мс. ImageMagick сообщает о deprecated convert.
- mix format --check-formatted, mix compile --warnings-as-errors, node --check, git diff --cached --check и python3 scripts/check_docs.py. mix run --no-start --no-compile scripts/boundaries.exs и mix xref graph --format cycles --fail-above 0. 840 модулей, 10 878 связей, 0 исключений и циклов.

Далее [этап 8](08.md). Для предпросмотра переиспользовать visitFlow и storefront. Сейчас вход в [public-booking.js](../../priv/static/public-booking.js) исключает preview. Обеспечить чтение view с теми же ограничениями черновика и запрет побочных действий. Полный CI и отправка в develop после всего ТЗ.
