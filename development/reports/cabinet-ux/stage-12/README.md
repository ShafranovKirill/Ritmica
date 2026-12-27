# Этап 12 · Аналитика и итоговая приёмка

25.12.2026 · feat/cabinet-ux · 2a33fab7 → d060c1e1 · [ТЗ](../../../../docs/specs/cabinet-ux-spec.md#s12) · [Матрица](../README.md#gallery)

## Результаты всех этапов

| Этап | Изменение | Версия |
| --- | --- | --- |
| [1](../stage-01/README.md) | Контрольные экраны и выбор варианта Б в Pen | 4db598fc |
| [2](../stage-02/README.md) | Поиск настроек, общая локальная навигация записи и уведомлений | 17c25197 |
| [3](../stage-03/README.md) | Первый вход, готовность Master и Pro, возврат к настройке | 23638243 |
| [4](../stage-04/README.md) | Область изменений компании, формы локации и пространства | b6bbcd96 |
| [5](../stage-05/README.md) | Разделены доступ сотрудника и видимость услуги для записи | e4f4f835 |
| [6](../stage-06/README.md) | Проверка услуги и сотрудника на дату без резервирования | a6967fef |
| [7](../stage-07/README.md) | Условия сегмента, переходы из воронки, возврат в выборку | 7f0cc97f |
| [8](../stage-08/README.md) | Каналы, разрешения, правила событий и история доставки | 0d3a0da7 |
| [9](../stage-09/README.md) | Проверка аудитории и возврат в кампанию без отправки | 527a95e2 |
| [10](../stage-10/README.md) | Виды и выдачи, история, скидки и бонусы | 6687c194 |
| [11](../stage-11/README.md) | Платежи, возвраты и локальная проверка настроек рекламы | c4aab407 |
| [12](#проверки) | Методики, исходные строки, возврат и проверка границ | d060c1e1 |

## Что проверяли

Chrome, Pro, локация Main, 01.01.2027, обе темы, 1440×900 и 390×844. Владелец и исполнитель Анна, синтетические данные в двух транзакциях ExUnit. Номера визитов отличаются. Вместо старого демо исходные кадры заново сняты на 2a33fab7. У трёх визитов Pilates одна тестовая оплата на 4 500 ₽. На Анну приходится один визит и 1 500 ₽, на Бориса два и 3 000 ₽. В личном отчёте Анны нет строк Бориса.

Повторно использованы [макеты Pen](../../../design/cabinet-ux.pen), [состояния](../stage-01/mockups/lKT6v.webp) и [узкая строка](../stage-01/mockups/ztza0.webp). Редактор не подтвердил открытие файла, нового листа нет. По V42–43, V46 и [VT07](../../../vivacrm/Экраны/07-аналитика/README.md) добавлены вопрос, методика на карточке и пояснение над строками. Ниже только кадры работающего приложения.

## Локация

reports/branch_report · В [карточках](../../../../lib/ritmica_web/live/reports/analytics_components.ex) вместе с числами видны правила отбора. Сравнение раскрывает предыдущие даты из ответа сервера. Для загрузки без рабочего времени нет определённой доли. Ноль отмен при наличии визитов остаётся нулём.

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![report до](before/report-light-1440.jpg)](before/report-light-1440.jpg) | [![report после](after/report-light-1440.jpg)](after/report-light-1440.jpg) |
| 390 · светлая | [![report до](before/report-light-390.jpg)](before/report-light-390.jpg) | [![report после](after/report-light-390.jpg)](after/report-light-390.jpg) |
| 1440 · тёмная | [![report до](before/report-dark-1440.jpg)](before/report-dark-1440.jpg) | [![report после](after/report-dark-1440.jpg)](after/report-dark-1440.jpg) |
| 390 · тёмная | [![report до](before/report-dark-390.jpg)](before/report-dark-390.jpg) | [![report после](after/report-dark-390.jpg)](after/report-dark-390.jpg) |

## Выручка

detail=revenue · Уточнено, что строка соответствует визиту и период определяется его началом. Дата кассовой операции может отличаться. Enter по выручке и возврат по ссылке сохраняют период. [Тест сверки](../../../../test/payments/reports_payroll_workplace_test.exs) проверяет также оплату, возврат, отмену и рабочие минуты.

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![detail до](before/detail-light-1440.jpg)](before/detail-light-1440.jpg) | [![detail после](after/detail-light-1440.jpg)](after/detail-light-1440.jpg) |
| 390 · светлая | [![detail до](before/detail-light-390.jpg)](before/detail-light-390.jpg) | [![detail после](after/detail-light-390.jpg)](after/detail-light-390.jpg) |
| 1440 · тёмная | [![detail до](before/detail-dark-1440.jpg)](before/detail-dark-1440.jpg) | [![detail после](after/detail-dark-1440.jpg)](after/detail-dark-1440.jpg) |
| 390 · тёмная | [![detail до](before/detail-dark-390.jpg)](before/detail-dark-390.jpg) | [![detail после](after/detail-dark-390.jpg)](after/detail-dark-390.jpg) |

## Компания

network/analytics/network · [ReportsLive](../../../../lib/ritmica_web/live/reports/reports_live.html.heex) указывает местный день каждой локации и поясняет переход из строки. Сетевой охват и право видеть исходные визиты проверяет прежний доменный запрос.

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![network_analytics до](before/network_analytics-light-1440.jpg)](before/network_analytics-light-1440.jpg) | [![network_analytics после](after/network_analytics-light-1440.jpg)](after/network_analytics-light-1440.jpg) |
| 390 · светлая | [![network_analytics до](before/network_analytics-light-390.jpg)](before/network_analytics-light-390.jpg) | [![network_analytics после](after/network_analytics-light-390.jpg)](after/network_analytics-light-390.jpg) |
| 1440 · тёмная | [![network_analytics до](before/network_analytics-dark-1440.jpg)](before/network_analytics-dark-1440.jpg) | [![network_analytics после](after/network_analytics-dark-1440.jpg)](after/network_analytics-dark-1440.jpg) |
| 390 · тёмная | [![network_analytics до](before/network_analytics-dark-390.jpg)](before/network_analytics-dark-390.jpg) | [![network_analytics после](after/network_analytics-dark-390.jpg)](after/network_analytics-dark-390.jpg) |

## Личная статистика

reports/personal_stats · Указаны источник личной суммы и область выборки. Проверены подмена performer, чужая локация, отсутствие привязки и отзыв права при открытой странице.

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![personal_stats до](before/personal_stats-light-1440.jpg)](before/personal_stats-light-1440.jpg) | [![personal_stats после](after/personal_stats-light-1440.jpg)](after/personal_stats-light-1440.jpg) |
| 390 · светлая | [![personal_stats до](before/personal_stats-light-390.jpg)](before/personal_stats-light-390.jpg) | [![personal_stats после](after/personal_stats-light-390.jpg)](after/personal_stats-light-390.jpg) |
| 1440 · тёмная | [![personal_stats до](before/personal_stats-dark-1440.jpg)](before/personal_stats-dark-1440.jpg) | [![personal_stats после](after/personal_stats-dark-1440.jpg)](after/personal_stats-dark-1440.jpg) |
| 390 · тёмная | [![personal_stats до](before/personal_stats-dark-390.jpg)](before/personal_stats-dark-390.jpg) | [![personal_stats после](after/personal_stats-dark-390.jpg)](after/personal_stats-dark-390.jpg) |

## Доски и вознаграждения

[Редактор](../../../../lib/ritmica_web/live/reports/board_editor.ex) показывает методику перед детализацией, охват, замену фильтров страницы и неприменимые фильтры. Расчёт с нулевым знаменателем отделён от нулевого результата, сбой расчёта от недостаточной выборки. Строки и состав Excel описаны рядом. При смене доски или смене фильтров карточки прежняя ссылка на выгрузку сбрасывается. См. [состав файла](../../../../lib/ritmica/reports/exports.ex).

[Расчёт](../../../../lib/ritmica_web/live/payroll/calculation.html.heex) объясняет ручную базу и поправки. В [истории](../../../../lib/ritmica_web/live/payroll/payroll_live.html.heex) одна строка соответствует зафиксированной ревизии за точный период. Автоматического начисления за посещение нет. Флаг доступности не менялся.

### Доска с раскрытой детализацией

Дополнительное состояние после изменений. На карточке отдельная локация. Отчёт по дате кассовой операции пуст за день будущих визитов. Проверено перемещение первой карточки вниз и обратно с Alt+↓ и Alt+↑.

| Окно | Светлая тема | Тёмная тема |
| --- | --- | --- |
| 1440 | [![Доска](after/board-light-1440.jpg)](after/board-light-1440.jpg) | [![Доска](after/board-dark-1440.jpg)](after/board-dark-1440.jpg) |
| 390 | [![Доска](after/board-light-390.jpg)](after/board-light-390.jpg) | [![Доска](after/board-dark-390.jpg)](after/board-dark-390.jpg) |

## Сверка защищённых экранов

[Условия этапа 1](../stage-01/controls.md). Здесь сравниваем компоновку и точки входа. На тестовой локации другие имена, даты, расписание и количество серий. Это не пиксельное совпадение данных демо. Изменения журнала с 80057bc0 касаются возврата из настройки по via=setup. Обычные пути не требуют этого параметра. Для карточки услуги допустимы уточнения этапов 5 и 6.

На 1440 px ширина сайдбара 225 px. В светлых кадрах обоих этапов перепад яркости на границе панели проходит между колонками 231 и 232 на широком экране и 269 и 270 на узком (отсчёт от нуля). На телефоне при открытии 270 px, в закрытом состоянии 0. Escape из визита возвращает в журнал с днём и видом, из услуги в список с выбранной локацией. Для двух серий взяты отдельные тестовые компании с управляемым расписанием из [сценария редакторов](../../../../test/browser/workplace_test.exs). В обычной компании без этого режима персональные серии недоступны.

### Журнал

| Окно | Контроль этапа 1 | Проверка этапа 12 |
| --- | --- | --- |
| 1440 · светлая | [![journal до](../stage-01/before/journal-light-1440.jpg)](../stage-01/before/journal-light-1440.jpg) | [![journal после](controls/journal-light-1440.jpg)](controls/journal-light-1440.jpg) |
| 390 · светлая | [![journal до](../stage-01/before/journal-light-390.jpg)](../stage-01/before/journal-light-390.jpg) | [![journal после](controls/journal-light-390.jpg)](controls/journal-light-390.jpg) |
| 1440 · тёмная | [![journal до](../stage-01/before/journal-dark-1440.jpg)](../stage-01/before/journal-dark-1440.jpg) | [![journal после](controls/journal-dark-1440.jpg)](controls/journal-dark-1440.jpg) |
| 390 · тёмная | [![journal до](../stage-01/before/journal-dark-390.jpg)](../stage-01/before/journal-dark-390.jpg) | [![journal после](controls/journal-dark-390.jpg)](controls/journal-dark-390.jpg) |

### Сайдбар и календарь

| Окно | Контроль этапа 1 | Проверка этапа 12 |
| --- | --- | --- |
| 1440 · светлая | [![sidebar до](../stage-01/before/sidebar-light-1440.jpg)](../stage-01/before/sidebar-light-1440.jpg) | [![sidebar после](controls/sidebar-light-1440.jpg)](controls/sidebar-light-1440.jpg) |
| 390 · светлая | [![sidebar до](../stage-01/before/sidebar-light-390.jpg)](../stage-01/before/sidebar-light-390.jpg) | [![sidebar после](controls/sidebar-light-390.jpg)](controls/sidebar-light-390.jpg) |
| 1440 · тёмная | [![sidebar до](../stage-01/before/sidebar-dark-1440.jpg)](../stage-01/before/sidebar-dark-1440.jpg) | [![sidebar после](controls/sidebar-dark-1440.jpg)](controls/sidebar-dark-1440.jpg) |
| 390 · тёмная | [![sidebar до](../stage-01/before/sidebar-dark-390.jpg)](../stage-01/before/sidebar-dark-390.jpg) | [![sidebar после](controls/sidebar-dark-390.jpg)](controls/sidebar-dark-390.jpg) |

### График

| Окно | Контроль этапа 1 | Проверка этапа 12 |
| --- | --- | --- |
| 1440 · светлая | [![work-schedule до](../stage-01/before/work-schedule-light-1440.jpg)](../stage-01/before/work-schedule-light-1440.jpg) | [![work-schedule после](controls/work-schedule-light-1440.jpg)](controls/work-schedule-light-1440.jpg) |
| 390 · светлая | [![work-schedule до](../stage-01/before/work-schedule-light-390.jpg)](../stage-01/before/work-schedule-light-390.jpg) | [![work-schedule после](controls/work-schedule-light-390.jpg)](controls/work-schedule-light-390.jpg) |
| 1440 · тёмная | [![work-schedule до](../stage-01/before/work-schedule-dark-1440.jpg)](../stage-01/before/work-schedule-dark-1440.jpg) | [![work-schedule после](controls/work-schedule-dark-1440.jpg)](controls/work-schedule-dark-1440.jpg) |
| 390 · тёмная | [![work-schedule до](../stage-01/before/work-schedule-dark-390.jpg)](../stage-01/before/work-schedule-dark-390.jpg) | [![work-schedule после](controls/work-schedule-dark-390.jpg)](controls/work-schedule-dark-390.jpg) |

### Персональные занятия

| Окно | Контроль этапа 1 | Проверка этапа 12 |
| --- | --- | --- |
| 1440 · светлая | [![personal-schedule до](../stage-01/before/personal-schedule-light-1440.jpg)](../stage-01/before/personal-schedule-light-1440.jpg) | [![personal-schedule после](controls/personal-schedule-light-1440.jpg)](controls/personal-schedule-light-1440.jpg) |
| 390 · светлая | [![personal-schedule до](../stage-01/before/personal-schedule-light-390.jpg)](../stage-01/before/personal-schedule-light-390.jpg) | [![personal-schedule после](controls/personal-schedule-light-390.jpg)](controls/personal-schedule-light-390.jpg) |
| 1440 · тёмная | [![personal-schedule до](../stage-01/before/personal-schedule-dark-1440.jpg)](../stage-01/before/personal-schedule-dark-1440.jpg) | [![personal-schedule после](controls/personal-schedule-dark-1440.jpg)](controls/personal-schedule-dark-1440.jpg) |
| 390 · тёмная | [![personal-schedule до](../stage-01/before/personal-schedule-dark-390.jpg)](../stage-01/before/personal-schedule-dark-390.jpg) | [![personal-schedule после](controls/personal-schedule-dark-390.jpg)](controls/personal-schedule-dark-390.jpg) |

### Групповые занятия

| Окно | Контроль этапа 1 | Проверка этапа 12 |
| --- | --- | --- |
| 1440 · светлая | [![group-schedule до](../stage-01/before/group-schedule-light-1440.jpg)](../stage-01/before/group-schedule-light-1440.jpg) | [![group-schedule после](controls/group-schedule-light-1440.jpg)](controls/group-schedule-light-1440.jpg) |
| 390 · светлая | [![group-schedule до](../stage-01/before/group-schedule-light-390.jpg)](../stage-01/before/group-schedule-light-390.jpg) | [![group-schedule после](controls/group-schedule-light-390.jpg)](controls/group-schedule-light-390.jpg) |
| 1440 · тёмная | [![group-schedule до](../stage-01/before/group-schedule-dark-1440.jpg)](../stage-01/before/group-schedule-dark-1440.jpg) | [![group-schedule после](controls/group-schedule-dark-1440.jpg)](controls/group-schedule-dark-1440.jpg) |
| 390 · тёмная | [![group-schedule до](../stage-01/before/group-schedule-dark-390.jpg)](../stage-01/before/group-schedule-dark-390.jpg) | [![group-schedule после](controls/group-schedule-dark-390.jpg)](controls/group-schedule-dark-390.jpg) |

### Визит

| Окно | Контроль этапа 1 | Проверка этапа 12 |
| --- | --- | --- |
| 1440 · светлая | [![visit до](../stage-01/before/visit-light-1440.jpg)](../stage-01/before/visit-light-1440.jpg) | [![visit после](controls/visit-light-1440.jpg)](controls/visit-light-1440.jpg) |
| 390 · светлая | [![visit до](../stage-01/before/visit-light-390.jpg)](../stage-01/before/visit-light-390.jpg) | [![visit после](controls/visit-light-390.jpg)](controls/visit-light-390.jpg) |
| 1440 · тёмная | [![visit до](../stage-01/before/visit-dark-1440.jpg)](../stage-01/before/visit-dark-1440.jpg) | [![visit после](controls/visit-dark-1440.jpg)](controls/visit-dark-1440.jpg) |
| 390 · тёмная | [![visit до](../stage-01/before/visit-dark-390.jpg)](../stage-01/before/visit-dark-390.jpg) | [![visit после](controls/visit-dark-390.jpg)](controls/visit-dark-390.jpg) |

### Услуга

| Окно | Контроль этапа 1 | Проверка этапа 12 |
| --- | --- | --- |
| 1440 · светлая | [![service-drawer до](../stage-01/before/service-drawer-light-1440.jpg)](../stage-01/before/service-drawer-light-1440.jpg) | [![service-drawer после](controls/service-drawer-light-1440.jpg)](controls/service-drawer-light-1440.jpg) |
| 390 · светлая | [![service-drawer до](../stage-01/before/service-drawer-light-390.jpg)](../stage-01/before/service-drawer-light-390.jpg) | [![service-drawer после](controls/service-drawer-light-390.jpg)](controls/service-drawer-light-390.jpg) |
| 1440 · тёмная | [![service-drawer до](../stage-01/before/service-drawer-dark-1440.jpg)](../stage-01/before/service-drawer-dark-1440.jpg) | [![service-drawer после](controls/service-drawer-dark-1440.jpg)](controls/service-drawer-dark-1440.jpg) |
| 390 · тёмная | [![service-drawer до](../stage-01/before/service-drawer-dark-390.jpg)](../stage-01/before/service-drawer-dark-390.jpg) | [![service-drawer после](controls/service-drawer-dark-390.jpg)](controls/service-drawer-dark-390.jpg) |

## Проверки

**Критерии интерфейса этапа 12 подтверждены. Общая приёмка CI остаётся открытой.** В [реестре](../README.md#gallery) проверены 23 состояния и 88 позиций по темам и ширинам. Для каждой есть оба изображения и ссылки в соответствующем отчёте. Этап 12 добавляет 16 пар, четыре дополнительных кадра доски и 28 контрольных кадров. Проверены размеры всех 64 новых JPEG. На 830 px при размере корневого шрифта 125 % ширина документа в отчётах локации, компании и исполнителя осталась 830 px.

В ходе регрессии выявлены два отклонения от требований проекта.

- После замены вкладок меню шапка настроек онлайн-записи перестала закрепляться. В тесте Chrome на 320 px после Escape страница переходила с позиции 915 на 0. [Локальное правило](../../../../priv/static/workplace/publication.css) и существующий замер высоты через HeaderTabs на [кнопке предпросмотра](../../../../lib/ritmica_web/live/publication/location_booking_live.ex) восстановили поведение. [Сценарий](../../../../test/browser/public_booking_test.exs) прошёл повторно в Pro и Master, включая 320, 390, 768 и 1440 px, карты, галерею и запись.
- Полный xref обнаружил взаимную зависимость Catalog и ServiceStaff. Запрос размещений услуги перенесён без изменения условий в [ServiceRead](../../../../lib/ritmica/catalog/service_read.ex). [Тест ограничения доступа](../../../../test/catalog/studio_workplace_test.exs) использует тот же публичный фасад, что и кабинет. Граф после переноса без циклов.

Команды выполнялись последовательно. Сначала на ritmica_test через порт 55439, затем для изоляции на одноразовой ritmica_test в PostgreSQL 17 с миграциями Ritmica.Release.migrate(). Постоянная демобаза не использовалась для тестов.

```sh
export MIX_ENV=test POSTGRES_DB=ritmica_test
mix format --check-formatted
mix compile --warnings-as-errors
elixir scripts/test_groups.exs matrix
mix run --no-start --no-compile scripts/boundaries.exs
mix xref graph --format cycles --fail-above 0
mix test
mix test test/foundation --warnings-as-errors
mix test test/catalog/spaces_concurrency_test.exs test/growth/{report_cards,workplace_analytics,reports_exchange}_test.exs test/payments/reports_payroll_workplace_test.exs test/workplace/{entity_navigation,visual_rules}_test.exs --warnings-as-errors
mix test test/catalog/studio_workplace_test.exs test/channels/booking_check_test.exs test/workplace/workspace_catalog_test.exs --warnings-as-errors
RITMICA_BROWSER=1 mix test test/browser --warnings-as-errors --max-cases 1
python3 -B scripts/test_check_docs.py
python3 scripts/check_docs.py 2a33fab7
git diff --check
```

- Формат, компиляция, матрица из девяти групп, границы (852 модуля, 11 433 связи, ноль исключений), xref, проверка документации и diff прошли.
- Первый общий прогон во время работы — 818 тестов, 11 браузерных исключены, 15 ошибок. В исходной тестовой БД остались организации и занятые адреса. На чистой БД в группе foundation прошли 100 из 101, остальные повторные наборы прошли полностью (39 и 57 тестов). Все 14 ошибок, кроме аудита, не повторились. Полный набор на чистой базе целиком не повторялся.
- На итоговой версии d060c1e1 вся группа Chrome прошла за 128,9 с, 11 тестов без ошибок. Дополнительно временные сценарии ExUnit и Chrome сняли отчёты и контрольные экраны. Они не добавлялись в CI. Макеты не использовались как подтверждение работы. Внешних отправок, реальных платежей, изменений доступа и деплоя не было.

**Открытая проверка.** [BusinessAuditTest](../../../../test/foundation/business_audit_test.exs) на строке 30 обнаруживает branch_map_previews. [Миграция](../../../../priv/repo/migrations/20261224000300_booking_map_previews.exs) появилась до начала работ над кабинетом. Тест и миграция не менялись с 80057bc0. В рамках UX не добавляли исключение из аудита. До общей приёмки нужно проверить назначение таблицы с владельцем аудита и повторить CI. Публикация образов и удалённый CI не запускались.

### Уточнение по удалённому CI · 27 декабря 2026

[Прогон 51996092571 от 26 декабря](https://github.com/ShafranovKirill/Ritmica/actions/runs/51996092571) для коммита `6e00fb5` подтвердил формат, компиляцию, границы модулей, сборку образа и восемь из девяти групп тестов. [Foundation](https://github.com/ShafranovKirill/Ritmica/actions/runs/51996092571/job/160765303724) завершился с одной ошибкой из 101 теста: прежняя неклассифицированная таблица `branch_map_previews`. `Backend required` не прошёл, публикация SHA-образа и обновление тега ветки пропущены. Это результат конкретного прогона, не подтверждение публикации или развёртывания; общая приёмка по-прежнему требует устранить причину ошибки аудита и повторить CI.
