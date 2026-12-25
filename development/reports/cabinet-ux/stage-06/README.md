# Этап 6 · Онлайн-запись в кабинете

25 декабря 2026 · [ТЗ](../../../../docs/specs/cabinet-ux-spec.md#s06) · [Реестр](../README.md) · [Макет Б](../../../design/cabinet-ux.pen)

Исходная версия `e4f4f835`, ветка `feat/cabinet-ux`. На локальном демо сверены контрольные суммы шести файлов приложения и стилей с рабочим деревом. Chrome, 1440×900 и 390×844, Pro, владелец «Ритмика · Движение», локация «Центр». Маршруты от `/panel/companies/1/`. Данные синтетические.

За основу взяты [статус и возврат в редактор](../stage-01/README.md), [D13–19, D21–29](../../../design/dikidi/live.pen) и [DS09–13](../../../design/dikidi-map.pen) для последовательности проверки, [V09 и V19](../../../design/vivacrm/vivacrm-map.pen) для группировки правил. В Ritmica у каждого результата есть область действия. Включённый переключатель не подтверждает доступность ссылки.

## Настройки страницы

`settings/online-booking?branch=1` · Видимость включена, адрес ожидает подтверждения платформой.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/booking-light-1440.jpg)](before/booking-light-1440.jpg) | [![После](after/booking-light-1440.jpg)](after/booking-light-1440.jpg) |
| Светлая · 390 | [![До](before/booking-light-390.jpg)](before/booking-light-390.jpg) | [![После](after/booking-light-390.jpg)](after/booking-light-390.jpg) |
| Тёмная · 1440 | [![До](before/booking-dark-1440.jpg)](before/booking-dark-1440.jpg) | [![После](after/booking-dark-1440.jpg)](after/booking-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/booking-dark-390.jpg)](before/booking-dark-390.jpg) | [![После](after/booking-dark-390.jpg)](after/booking-dark-390.jpg) |

## Обзор в продвижении

`online-booking?branch=1` · Тот же адрес и тот же статус. Владелец переходит к настройкам из шапки.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/promotion-light-1440.jpg)](before/promotion-light-1440.jpg) | [![После](after/promotion-light-1440.jpg)](after/promotion-light-1440.jpg) |
| Светлая · 390 | [![До](before/promotion-light-390.jpg)](before/promotion-light-390.jpg) | [![После](after/promotion-light-390.jpg)](after/promotion-light-390.jpg) |
| Тёмная · 1440 | [![До](before/promotion-dark-1440.jpg)](before/promotion-dark-1440.jpg) | [![После](after/promotion-dark-1440.jpg)](after/promotion-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/promotion-dark-390.jpg)](before/promotion-dark-390.jpg) | [![После](after/promotion-dark-390.jpg)](after/promotion-dark-390.jpg) |

## Правила записи и отмены

`online-booking/availability?branch=1&via=settings` · Условия выбранной локации. Правила денежных возвратов остаются в финансах.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/rules-light-1440.jpg)](before/rules-light-1440.jpg) | [![После](after/rules-light-1440.jpg)](after/rules-light-1440.jpg) |
| Светлая · 390 | [![До](before/rules-light-390.jpg)](before/rules-light-390.jpg) | [![После](after/rules-light-390.jpg)](after/rules-light-390.jpg) |
| Тёмная · 1440 | [![До](before/rules-dark-1440.jpg)](before/rules-dark-1440.jpg) | [![После](after/rules-dark-1440.jpg)](after/rules-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/rules-dark-390.jpg)](before/rules-dark-390.jpg) | [![После](after/rules-dark-390.jpg)](after/rules-dark-390.jpg) |

## Переход к источнику

`settings/services?branch=1&via=booking` · Общая ссылка «Услуги» открывает список с возвратом в онлайн-запись.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/repair-light-1440.jpg)](before/repair-light-1440.jpg) | [![После](after/repair-light-1440.jpg)](after/repair-light-1440.jpg) |
| Светлая · 390 | [![До](before/repair-light-390.jpg)](before/repair-light-390.jpg) | [![После](after/repair-light-390.jpg)](after/repair-light-390.jpg) |
| Тёмная · 1440 | [![До](before/repair-dark-1440.jpg)](before/repair-dark-1440.jpg) | [![После](after/repair-dark-1440.jpg)](after/repair-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/repair-dark-390.jpg)](before/repair-dark-390.jpg) | [![После](after/repair-dark-390.jpg)](after/repair-dark-390.jpg) |

## Карточка услуги

В списке открыта услуга «Пилатес на реформере». После Escape фокус возвращается к услуге, затем по ссылке в шапке открывается редактор исходной локации.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/service-drawer-light-1440.jpg)](before/service-drawer-light-1440.jpg) | [![После](after/service-drawer-light-1440.jpg)](after/service-drawer-light-1440.jpg) |
| Светлая · 390 | [![До](before/service-drawer-light-390.jpg)](before/service-drawer-light-390.jpg) | [![После](after/service-drawer-light-390.jpg)](after/service-drawer-light-390.jpg) |
| Тёмная · 1440 | [![До](before/service-drawer-dark-1440.jpg)](before/service-drawer-dark-1440.jpg) | [![После](after/service-drawer-dark-1440.jpg)](after/service-drawer-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/service-drawer-dark-390.jpg)](before/service-drawer-dark-390.jpg) | [![После](after/service-drawer-dark-390.jpg)](after/service-drawer-dark-390.jpg) |

## Предпросмотр

Окно телефона в редакторе страницы. Проверяем, что при закрытии сохраняются прокрутка и фокус на кнопке открытия.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/preview-light-1440.jpg)](before/preview-light-1440.jpg) | [![После](after/preview-light-1440.jpg)](after/preview-light-1440.jpg) |
| Светлая · 390 | [![До](before/preview-light-390.jpg)](before/preview-light-390.jpg) | [![После](after/preview-light-390.jpg)](after/preview-light-390.jpg) |
| Тёмная · 1440 | [![До](before/preview-dark-1440.jpg)](before/preview-dark-1440.jpg) | [![После](after/preview-dark-1440.jpg)](after/preview-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/preview-dark-390.jpg)](before/preview-dark-390.jpg) | [![После](after/preview-dark-390.jpg)](after/preview-dark-390.jpg) |

## Проверка выбранной пары

До этапа окно отсутствовало. Слева показана прежняя точка входа в демо. Справа — [браузерная фикстура](../../../../test/browser/public_booking_test.exs) в `ritmica_test` с опубликованной страницей, подтверждённым поддоменом, услугой Pilates и сменой Trainer. Эти кадры показывают разные данные. Демо оставлено с неподтверждённым адресом.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/booking-light-1440.jpg)](before/booking-light-1440.jpg) | [![После](after/check-light-1440.jpg)](after/check-light-1440.jpg) |
| Светлая · 390 | [![До](before/booking-light-390.jpg)](before/booking-light-390.jpg) | [![После](after/check-light-390.jpg)](after/check-light-390.jpg) |
| Тёмная · 1440 | [![До](before/booking-dark-1440.jpg)](before/booking-dark-1440.jpg) | [![После](after/check-dark-1440.jpg)](after/check-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/booking-dark-390.jpg)](before/booking-dark-390.jpg) | [![После](after/check-dark-390.jpg)](after/check-dark-390.jpg) |

## Что изменилось

- [В редакторе и обзоре](../../../../lib/ritmica_web/live/publication/location_booking_live.ex) результат вынесен перед настройками. Сохранённая видимость, состояние ссылки и несохранённые изменения показаны отдельно. [Локальное меню](../../../../lib/ritmica_web/components/branch_settings_navigation.ex) ведёт к статусу, настройкам и разрешённым источникам. [Правила](../../../../lib/ritmica_web/live/studio/rules_section.html.heex) показывают охват, примеры и исключения услуги.
- [Боковое окно](../../../../lib/ritmica_web/live/publication/location_booking_check.ex) использует WorkplaceControls.editor_dialog с закрытием событием. Для существующих окон сохранено закрытие ссылкой. Стили ограничены [онлайн-записью](../../../../priv/static/workplace/publication.css). В Master нет выбора сотрудника. При изменении условий прежний результат снимается. Проверка привязана к конкретному запросу и открытому окну.
- [Возврат](../../../../lib/ritmica_web/live/publication/publication_navigation.ex) передаёт источник, дату и идентификаторы. В Chrome для занятого дня открыли конкретную услугу, вернулись в проверку, открыли конкретного сотрудника, изменили должность на тестовых данных и вернулись к той же дате. Время нужно проверить заново.
- [Проверка записи](../../../../lib/ritmica/public_booking.ex) использует [опубликованную версию](../../../../lib/ritmica/publication/location_page.ex) и одно дневное чтение. Выбор ограничен разрешённой локацией, услугой, исполнителем и местной датой. Возвращается первый доступный старт. Ручная запись и расписание остаются прежними. Изменений источников, проекций и инвалидации нет.
- [Проверка условий оплаты](../../../../lib/ritmica/payments.ex) выполняется локально. Обязательная предоплата требует подходящей суммы, валюты, способа оплаты и доступного магазина. Неподтверждённые условия не дают статуса готовности. Внешний платёж не выполнялся. Найденный интервал не резервируется.

## Проверки и область регрессии

В [37 критериях](../../../../docs/specs/location-online-booking-spec.md#acceptance) затронуты навигация, права, черновик и предпросмотр (01–07, 09, 12), ссылка, видимость и пара (13–20), правила (27), совместимость, оформление и адаптивность (28, 31–32, 34–37). Это выборочная регрессия связанных сценариев. Карты, фотографии, основной сайдбар, журнал, публичный интерфейс, выпуск страницы и платёжные операции не перерабатывались.

[Проверки на фикстурах](../../../../test/channels/booking_check_test.exs) охватывают успешную проверку без предоплаты и с обязательной предоплатой, недоступный магазин, несовместимые способы оплаты, отсутствие пары, занятый день, исключение услуги, смену исполнителя и локации, отзыв разрешения, несохранённую видимость и сохранность черновика при одновременном изменении страницы. Запоздалый результат в тесте передаётся по управляемому сигналу в LiveView.

Предел для нового запроса — один опубликованный день по явному действию. При разработке QueryProbe на одной фикстуре зарегистрировал 19 событий Repo для исходного публичного запроса starts, 28 для успешного дневного чтения из кабинета и 31 для пустого дня. В кабинете дополнительно проверяются доступ и актуальная публикация. Это измерение доменного вызова без отрисовки, открытия списка и повторной проверки прав в интерфейсе. В тесте успешного дня проверены одна выборка из offerings, отсутствие записей в БД, визитов и попыток платежа.

В Chrome прошли 1440×900 и 390×844 в двух темах, обе стороны порога 807/808 px по ширине контейнера, а также проверка ширины документа на 320 и 768 px с обычным и увеличенным до 200% текстом. Проверены фокус, стрелки и Escape в меню поверх бокового окна, переходы из правил, отмена и сохранение при смене места. При повторном прогоне тест меню нажимал «Языки» до завершения установки фокуса. После добавления ожидания текущего пункта весь сценарий прошёл два раза подряд.

При ревью исправлены потеря возврата после сохранения сотрудника, потеря черновика при одновременной правке видимости и ложная готовность при несовместимых условиях оплаты. При проверке границ внесены отсутствовавшие в [реестре](../../../../scripts/boundaries/modules.txt) модули настроек и первого запуска этапов 2–3. Карточка услуги этапа 5 теперь читает назначения через [фасад каталога](../../../../lib/ritmica/catalog.ex) и использует разрешённые локации из Access. Исключения и направления зависимостей не менялись. Повторное ревью существенных замечаний не выявило.

### Команды

```bash
export MIX_ENV=test POSTGRES_PORT=32768 POSTGRES_DB=ritmica_test
elixir scripts/test_groups.exs matrix
mix run --no-start --no-compile scripts/boundaries.exs
mix compile --warnings-as-errors
mix xref graph --format cycles --label compile-connected
mix test --max-cases 1 test/channels/{public_booking_forms,individual_booking,master_pro_acceptance,public_branch_paths}_test.exs test/scheduling/read_profile_test.exs:13 test/scheduling/read_profile_test.exs:48 test/payments/payments_test.exs:140 test/payments/payments_test.exs:356 test/payments/payments_test.exs:372 test/payments/payments_test.exs:422
mix test --max-cases 1 test/channels/{booking_check,publication_workplace}_test.exs test/workplace/{network_workspace,visual_rules,entity_navigation}_test.exs test/workplace/workplace_access_test.exs:1011 test/catalog/branch_settings_test.exs test/catalog/staff_profile_test.exs test/workplace/workspace_catalog_test.exs test/payments/payments_test.exs:169 test/catalog/studio_workplace_test.exs:826 test/catalog/studio_workplace_test.exs:898
docker compose stop app
RITMICA_BROWSER=1 mix test --max-cases 1 test/browser/public_booking_test.exs:7 test/browser/workplace_test.exs:12
unset MIX_ENV POSTGRES_PORT POSTGRES_DB
./scripts/demo.sh
```

Для съёмки проверки переменная `STAGE06_SCREENSHOTS` указывает на каталог `after` этого отчёта. Повторная съёмка перезаписывает четыре файла `check-*.jpg`. В отчёт не включены сессионные данные.

**Результат.** Прошли 39 проверок публичных сценариев и 72 проверки кабинета и связанных модулей, всего 111. В Chrome прошли три сценария — редактор онлайн-записи и редакторы группового и персонального графика. Прошли матрица CI, проверка форматирования изменённых файлов Elixir, компиляция со строгими предупреждениями и `git diff --check`. Проверка границ охватила 852 модуля и 11 372 связи, исключений нет. Xref не обнаружил циклов compile-connected. Демо пересобрано на 4000.
