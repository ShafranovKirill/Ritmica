# Этап 2 · Главная настроек и навигация

[Реестр](../README.md) · [Требования](../../../../docs/specs/cabinet-ux-spec.md#s02) · [Вариант Б](../stage-01/README.md) · [Pen](../../../design/cabinet-ux.pen)

25 декабря 2026 · `feat/cabinet-ux` · Pro, владелец «Ритмика · Движение», Центр. Синтетические данные локального демо. До изменений сверены файлы `lib` и `shell.css` запущенного контейнера с исходниками `4db598fc`. У образа нет метки коммита. Обе серии сняты в Chrome на порту 4000 с системной темой отдельного контекста, масштабом 1 и окнами 1440×900 и 390×844. Маршруты указаны относительно `/panel/companies/1/`.

Итоговый коммит содержит этот отчёт. Получить SHA можно командой `git log -1 --format=%H --diff-filter=A -- development/reports/cabinet-ux/stage-02/README.md`.

## Что изменилось

- На главной приходилось просматривать все группы. [SettingsOverview](../../../../lib/ritmica_web/components/settings_overview.ex) показывает место работы, поиск FilterBar и ссылки с пояснениями в SaladUI.Card. Высота карточки зависит от содержания. [StudioLive](../../../../lib/ritmica_web/live/studio/studio_live.ex) сохраняет запрос в `q`. Поиск работает с уже разрешёнными ссылками без запросов к поставщикам и расчёта свободного времени.
- [BranchSettingsNavigation](../../../../lib/ritmica_web/components/branch_settings_navigation.ex) выводит одно меню для трёх экранов записи и двух экранов уведомлений. В колонке 224 px виден текущий пункт. Зазор 24 px. Если для формы остаётся меньше 560 px, [кнопка и список SaladUI (реализация на момент приёмки)](https://github.com/ShafranovKirill/Ritmica/blob/d060c1e11d473cd4e58cc54038fad0aa5d6a758d/priv/static/workplace/settings-section-navigation.js) заменяют колонку. Позднее этот скрипт удалён; актуальная навигация использует `BranchSettingsNavigation.tabs` и `AdminFields.header_tabs`. [Стили](../../../../priv/static/workplace/shell.css) учитывают ширину содержимого. Правила и профильные ТЗ обновлены. В остальных разделах сохранены вкладки.
- [Образец Б](../stage-01/README.md) опирается на D13–15, V02, V09–19 и [VT09](../../../vivacrm/Экраны/09-основные-настройки/README.md). В отличие от схемы, показаны реальные подразделы и действующие статусы. Статус страницы записи остаётся над навигацией, справочные ссылки перенесены к форме. Проверка готовности и история доставки относятся к этапам 6 и 8. Боковое окно не требовало расширения.

## Новые состояния

| Действие | Светлая тема · 390 | Тёмная тема · 390 |
| --- | --- | --- |
| [Из настроек](before/settings-light-390.jpg) найти SMS | [Два назначения](after/sms-light-390.jpg) | [Два назначения](after/sms-dark-390.jpg) |
| [Из настроек](before/settings-dark-390.jpg) ввести отсутствующий пункт | [Сброс](after/empty-light-390.jpg) | [Сброс](after/empty-dark-390.jpg) |
| [Вместо вкладок](before/booking-light-390.jpg) раскрыть раздел | [Меню](after/menu-light-390.jpg) | [Меню](after/menu-dark-390.jpg) |

## Сравнение

### Главная настроек

`settings?branch=1`

| Окно и тема | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Главная настроек · до](before/settings-light-1440.jpg)](before/settings-light-1440.jpg) | [![Главная настроек · после](after/settings-light-1440.jpg)](after/settings-light-1440.jpg) |
| 390 · светлая | [![Главная настроек · до](before/settings-light-390.jpg)](before/settings-light-390.jpg) | [![Главная настроек · после](after/settings-light-390.jpg)](after/settings-light-390.jpg) |
| 1440 · тёмная | [![Главная настроек · до](before/settings-dark-1440.jpg)](before/settings-dark-1440.jpg) | [![Главная настроек · после](after/settings-dark-1440.jpg)](after/settings-dark-1440.jpg) |
| 390 · тёмная | [![Главная настроек · до](before/settings-dark-390.jpg)](before/settings-dark-390.jpg) | [![Главная настроек · после](after/settings-dark-390.jpg)](after/settings-dark-390.jpg) |

### Страница записи

`settings/online-booking?branch=1`

| Окно и тема | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Страница записи · до](before/booking-light-1440.jpg)](before/booking-light-1440.jpg) | [![Страница записи · после](after/booking-light-1440.jpg)](after/booking-light-1440.jpg) |
| 390 · светлая | [![Страница записи · до](before/booking-light-390.jpg)](before/booking-light-390.jpg) | [![Страница записи · после](after/booking-light-390.jpg)](after/booking-light-390.jpg) |
| 1440 · тёмная | [![Страница записи · до](before/booking-dark-1440.jpg)](before/booking-dark-1440.jpg) | [![Страница записи · после](after/booking-dark-1440.jpg)](after/booking-dark-1440.jpg) |
| 390 · тёмная | [![Страница записи · до](before/booking-dark-390.jpg)](before/booking-dark-390.jpg) | [![Страница записи · после](after/booking-dark-390.jpg)](after/booking-dark-390.jpg) |

### Правила записи и отмены

`online-booking/availability?branch=1&via=settings`

| Окно и тема | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Правила записи и отмены · до](before/rules-light-1440.jpg)](before/rules-light-1440.jpg) | [![Правила записи и отмены · после](after/rules-light-1440.jpg)](after/rules-light-1440.jpg) |
| 390 · светлая | [![Правила записи и отмены · до](before/rules-light-390.jpg)](before/rules-light-390.jpg) | [![Правила записи и отмены · после](after/rules-light-390.jpg)](after/rules-light-390.jpg) |
| 1440 · тёмная | [![Правила записи и отмены · до](before/rules-dark-1440.jpg)](before/rules-dark-1440.jpg) | [![Правила записи и отмены · после](after/rules-dark-1440.jpg)](after/rules-dark-1440.jpg) |
| 390 · тёмная | [![Правила записи и отмены · до](before/rules-dark-390.jpg)](before/rules-dark-390.jpg) | [![Правила записи и отмены · после](after/rules-dark-390.jpg)](after/rules-dark-390.jpg) |

### Языки

`settings/languages?branch=1&via=settings`

| Окно и тема | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Языки · до](before/languages-light-1440.jpg)](before/languages-light-1440.jpg) | [![Языки · после](after/languages-light-1440.jpg)](after/languages-light-1440.jpg) |
| 390 · светлая | [![Языки · до](before/languages-light-390.jpg)](before/languages-light-390.jpg) | [![Языки · после](after/languages-light-390.jpg)](after/languages-light-390.jpg) |
| 1440 · тёмная | [![Языки · до](before/languages-dark-1440.jpg)](before/languages-dark-1440.jpg) | [![Языки · после](after/languages-dark-1440.jpg)](after/languages-dark-1440.jpg) |
| 390 · тёмная | [![Языки · до](before/languages-dark-390.jpg)](before/languages-dark-390.jpg) | [![Языки · после](after/languages-dark-390.jpg)](after/languages-dark-390.jpg) |

### Каналы и события

`settings/notifications?branch=1`

| Окно и тема | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Каналы и события · до](before/notifications-light-1440.jpg)](before/notifications-light-1440.jpg) | [![Каналы и события · после](after/notifications-light-1440.jpg)](after/notifications-light-1440.jpg) |
| 390 · светлая | [![Каналы и события · до](before/notifications-light-390.jpg)](before/notifications-light-390.jpg) | [![Каналы и события · после](after/notifications-light-390.jpg)](after/notifications-light-390.jpg) |
| 1440 · тёмная | [![Каналы и события · до](before/notifications-dark-1440.jpg)](before/notifications-dark-1440.jpg) | [![Каналы и события · после](after/notifications-dark-1440.jpg)](after/notifications-dark-1440.jpg) |
| 390 · тёмная | [![Каналы и события · до](before/notifications-dark-390.jpg)](before/notifications-dark-390.jpg) | [![Каналы и события · после](after/notifications-dark-390.jpg)](after/notifications-dark-390.jpg) |

### Маркетинговые рассылки

`settings/campaigns?branch=1`

| Окно и тема | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Маркетинговые рассылки · до](before/channels-light-1440.jpg)](before/channels-light-1440.jpg) | [![Маркетинговые рассылки · после](after/channels-light-1440.jpg)](after/channels-light-1440.jpg) |
| 390 · светлая | [![Маркетинговые рассылки · до](before/channels-light-390.jpg)](before/channels-light-390.jpg) | [![Маркетинговые рассылки · после](after/channels-light-390.jpg)](after/channels-light-390.jpg) |
| 1440 · тёмная | [![Маркетинговые рассылки · до](before/channels-dark-1440.jpg)](before/channels-dark-1440.jpg) | [![Маркетинговые рассылки · после](after/channels-dark-1440.jpg)](after/channels-dark-1440.jpg) |
| 390 · тёмная | [![Маркетинговые рассылки · до](before/channels-dark-390.jpg)](before/channels-dark-390.jpg) | [![Маркетинговые рассылки · после](after/channels-dark-390.jpg)](after/channels-dark-390.jpg) |

### Карточка услуги · контроль

`settings/services?branch=1&service_info=1`

| Окно и тема | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Карточка услуги · до](before/service-light-1440.jpg)](before/service-light-1440.jpg) | [![Карточка услуги · после](after/service-light-1440.jpg)](after/service-light-1440.jpg) |
| 390 · светлая | [![Карточка услуги · до](before/service-light-390.jpg)](before/service-light-390.jpg) | [![Карточка услуги · после](after/service-light-390.jpg)](after/service-light-390.jpg) |
| 1440 · тёмная | [![Карточка услуги · до](before/service-dark-1440.jpg)](before/service-dark-1440.jpg) | [![Карточка услуги · после](after/service-dark-1440.jpg)](after/service-dark-1440.jpg) |
| 390 · тёмная | [![Карточка услуги · до](before/service-dark-390.jpg)](before/service-dark-390.jpg) | [![Карточка услуги · после](after/service-dark-390.jpg)](after/service-dark-390.jpg) |

### Журнал · контроль

`locations/1/journal?day=2026-12-25&view=day`

| Окно и тема | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Журнал · до](before/journal-light-1440.jpg)](before/journal-light-1440.jpg) | [![Журнал · после](after/journal-light-1440.jpg)](after/journal-light-1440.jpg) |
| 390 · светлая | [![Журнал · до](before/journal-light-390.jpg)](before/journal-light-390.jpg) | [![Журнал · после](after/journal-light-390.jpg)](after/journal-light-390.jpg) |
| 1440 · тёмная | [![Журнал · до](before/journal-dark-1440.jpg)](before/journal-dark-1440.jpg) | [![Журнал · после](after/journal-dark-1440.jpg)](after/journal-dark-1440.jpg) |
| 390 · тёмная | [![Журнал · до](before/journal-dark-390.jpg)](before/journal-dark-390.jpg) | [![Журнал · после](after/journal-dark-390.jpg)](after/journal-dark-390.jpg) |

### График работы · контроль

`locations/1/work-schedule?day=2026-12-25`

| Окно и тема | До | После |
| --- | --- | --- |
| 1440 · светлая | [![График работы · до](before/schedule-light-1440.jpg)](before/schedule-light-1440.jpg) | [![График работы · после](after/schedule-light-1440.jpg)](after/schedule-light-1440.jpg) |
| 390 · светлая | [![График работы · до](before/schedule-light-390.jpg)](before/schedule-light-390.jpg) | [![График работы · после](after/schedule-light-390.jpg)](after/schedule-light-390.jpg) |
| 1440 · тёмная | [![График работы · до](before/schedule-dark-1440.jpg)](before/schedule-dark-1440.jpg) | [![График работы · после](after/schedule-dark-1440.jpg)](after/schedule-dark-1440.jpg) |
| 390 · тёмная | [![График работы · до](before/schedule-dark-390.jpg)](before/schedule-dark-390.jpg) | [![График работы · после](after/schedule-dark-390.jpg)](after/schedule-dark-390.jpg) |

## Проверки и решение

Этап принят по проверенным сценариям. В Chrome нет горизонтального переполнения документа на шести изменённых экранах, в том числе при размере корневого шрифта 125% на 390 px. На всех пяти маршрутах при ширине контейнера 808,06–808,41 px видна колонка, при 807,13–807,44 px — кнопка. При окне 1000 px сворачивание основной панели возвращает колонку. Enter открывает меню с фокусом на текущем пункте, стрелка вниз выбирает следующий, Escape возвращает фокус. Проверены Tab и Shift+Tab.

- Владелец видит 17 ссылок. «Где принимаю» находит локацию, «возврат» — финансовые правила, SMS — события и кампании. После перехода, Back и обновления остались два результата и локация. Сброс после 160 символов вернул все группы. Администратор с двумя пунктами лояльности не видит SMS и не получает меню по прямой ссылке на рассылки. Смена места штатно открывает журнал Парка, в настройках Парка ссылка и редактор используют `branch=2`.
- На ревью обнаружены неоднозначный возврат из сертификатов и лишняя карточка адреса Master при поиске. Исправлено и повторно проверено в Chrome и на ревью. Фокус восстанавливается на `setting-certificate_types`. В Master в пустой выдаче остаётся действие сброса. Для неизвестного состояния английского языка дано нейтральное пояснение.
- Карточка услуги и график совпали побайтно во всех четырёх сочетаниях. В журнале сместилась линия текущего времени. Публичная страница, карты, галереи, формы визитов и основная панель не редактировались. Полный обход всех ролей, поставщиков и публичных сценариев не проводился. Переключение избранного в демо не выполнялось.
- Команды ниже выполнялись с отдельной базой `ritmica_test`. Первый прогон выявил две ошибки в проверках поиска, включая старый маршрут. После исправления итоговый прогон дал 85 тестов без сбоев. Два запуска Chrome добавили четыре успешных теста. Проверены редактор записи, выход с изменениями, CRM, лояльность, групповые и персональные редакторы. После проверки возвращено демо через `./scripts/demo.sh`, готовность подтверждена.

```bash
export MIX_ENV=test POSTGRES_DB=ritmica_test POSTGRES_PORT=32768
mix test test/workplace/{network_workspace,visual_rules,entity_navigation,workplace_access}_test.exs test/channels/publication_workplace_test.exs test/growth/{operations_workplace,growth_workplace}_test.exs --max-cases 1
# Со свободным портом 4000
RITMICA_BROWSER=1 mix test test/browser/public_booking_test.exs:7 test/browser/workplace_test.exs:162
RITMICA_BROWSER=1 mix test test/browser/workplace_test.exs:12
```
