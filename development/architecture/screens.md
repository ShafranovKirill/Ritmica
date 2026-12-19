# Матрица визуальной приёмки

[Очередь](README.md) · [ТЗ, §9](../../docs/specs/architecture-spec.md) · [Маршруты приложения](../../lib/ritmica_web/router.ex)

Это план обхода, а не список подтверждённых дефектов. До правок развернуть группы в конкретные маршруты по router.ex, навигации и состояниям внутри LiveView. Пометить экраны, доступные только в определённом режиме или при включённом модуле. Для каждого маршрута указать задачу, которая его закрывает. Если эталон уже соблюдён, приложить результат проверки без косметической переделки.

| Группа | Что открыть и проверить | Особая проверка | Задача |
| --- | --- | --- | --- |
| Групповое и персональное расписание | Серия, дата, действия, участники, история, заметки | Эталон, длинные названия, сортировка и время | 8.1 |
| Журнал и окна | Календарь, запись, перенос, отмена, ведомость, списание | Одинаковая карточка по прямой ссылке и из клиента | 8.1 |
| Клиентская база | Поиск, сегменты, карточка, контакты, выдачи, обмен | Нет дублей фильтров и отдельной декоративной панели сегментов | 8.2 |
| CRM | Воронка, этапы, конверсии, ожидание, уведомления | Воронка сохраняет понятные переходы, списки используют общую панель | 8.2 |
| Услуги | Категории, каталог, услуга, назначения, локальные настройки | Общий объект и настройка филиала различимы | 8.3 |
| Команда | Профиль, смены, приглашения, роли и доступ | Длинный перечень прав и отказ при недостаточном доступе | 8.3 |
| Организация | Филиалы, пространства, настройки, избранное, сводные списки | Один диалог создания, переключение области и возврат | 8.3 |
| Финансы | Кассы, платежи, чеки, операции, подключение магазина | Суммы, возвраты, повтор и состояние ожидания | 8.4 |
| Лояльность | Акции, скидки, бонусы, типы и выдачи, сертификаты, абонементы | Остатки, статусы, история, переход к визиту | 8.4 |
| Отчёты и зарплаты | Периоды, сводка, детализация, экспорт, начисления | Широкие таблицы, отрицательные суммы, графики и ограниченные права | 8.4 |
| Публикация | Редактор записи, предпросмотр, настройки, ссылки | Разделить оформление редактора и брендинг результата | 8.5 |
| Гостевые поверхности | Публичная запись, встроенная форма, вход, подтверждение, ошибка | Пользовательская палитра, узкий контейнер, изоляция внутренних полей | 8.5 |
| Оператор | Списки, организация, проверка сайта, доступ и служебные действия | Отдельная сессия, подтверждения и возврат | 8.5 |

## Строка отчёта для каждого маршрута

| Маршрут и состояние | Режим и роль | Расхождение или обоснованное исключение | Компонент | 390 / 1440, обе темы | Клавиатура, ошибка, возврат | Подтверждение и статус |
| --- | --- | --- | --- | --- | --- | --- |
| Заполнить при обходе | | | | | | |

Для публичных форм без выбора темы проверять доступные палитры. Внешние платёжные страницы вне контроля Ritmica исключить, проверить собственные экраны перехода и возврата. Не совершать реальные платежи и рассылки.

## Этап 1 · исходный вид и проверенные переходы

[Протокол и ограничения](01-report.md) · [24 исходных снимка](performance/reference). Начало каждого адреса — `/admin/organizations/3/`. Дата демо — 17.12.2026. Владелец Pro, локальные синтетические данные Sorella. Для каждой пары проверены 390×844 и 1440×900, light и dark. Имя снимка складывается из маршрута расписания, состояния list, series или form, ширины и темы.

| Маршрут | Что зафиксировано | Результат |
| --- | --- | --- |
| `branches/1/groups?day=2026-12-17` | [Список](performance/reference/groups-list-1440-light.png), [серия 6](performance/reference/groups-series-390-dark.png), [schedule=1](performance/reference/groups-form-1440-dark.png) | Образец групповой таблицы, фильтров, карточки и создания для 8.1 |
| `branches/1/personal-schedule?day=2026-12-17` | [Список](performance/reference/personal-schedule-list-390-light.png), [серия 35](performance/reference/personal-schedule-series-1440-dark.png), [schedule=1](performance/reference/personal-schedule-form-390-dark.png) | Образец персональной таблицы, дат, выбора и создания для 8.1 |
| `operations/clients?branch=1&client=1&tab=notes` | Визиты, заметки, контакты, edit, возврат | 1.2 · Повторная загрузка таблицы устранена. У администратора без контактов нет вкладки. Визуальная приёмка раздела остаётся в 8.2 |
| `finance/passes?branch=1&detail=1&tab=history` и `finance/certificates?branch=1&detail=1&tab=history` | Список, карточка, история, возврат. У абонемента также поиск, фильтр и выдача | 1.3–1.4 · Убрана загрузка старой строки. Доступ к истории проверен у владельца и администратора. Остальной обход в 8.4 |

Исходные компоненты — [GroupsLive](../../lib/ritmica_web/live/groups/groups_live.html.heex), WorkplaceSidebar, AdminFields.page_header и create_dialog, [SeriesDates](../../lib/ritmica_web/live/groups/series_dates.html.heex), TableCollection, ScheduleDrawer, DetailPanel, FilterBar, SelectField и SaladUI. В 1.2–1.4 изменились запросы. Разметка EntityDrawer, связанный фокус и набор визуальных компонентов сохранены.

## Этап 2 · исходное состояние

17.12, владелец демо, 390×844 и 1440×900 в светлой и тёмной теме. До правок сохранены снимки в tmp/lists-before-*.png. Эталон — branches/1/groups и branches/1/personal-schedule (schedules, FilterBar, DataTable, TableCollection). В settings/service и network/{records,customers} виден номер единственной страницы, размер 25. В operations/notifications может быть две порции по 100. В finance/{passes,certificates} загружается вся история. В operations/clients и crm/{segments,bonuses,loyalty,campaigns,funnel} разный размер выдачи. Дополнительно снят branches/1/journal.

### Этап 2 · проверка после переноса

[60 пар SHA-256 и переполнение](performance/lists-browser.json) · [Карта и тесты](02-report.md). Chromium, синтетическое демо. По всем 15 маршрутам у владельца до и после разность ширины документа и окна равна 0 при 390×844 и 1440×900, светлая и тёмная схема. Снимки фиксируют состояние экрана, динамическое время и события входа могут менять пиксели.

| Маршрут / компонент | До и после | Состояние и проверка |
| --- | --- | --- |
| branches/1/groups, personal-schedule, journal | [Группы до](performance/lists/before-390-dark-branches-1-groups.png) и [после](performance/lists/after-390-dark-branches-1-groups.png), [персональное до](performance/lists/before-1440-light-branches-1-personal-schedule.png) и [после](performance/lists/after-1440-light-branches-1-personal-schedule.png) | Расписания остаются образцом, список на сервере. Окна визита, занятость, серии и обычная неделя дополнительно покрыты LiveView |
| crm/loyalty, bonuses, segments, campaigns, funnel | [Скидки до](performance/lists/before-390-light-crm-loyalty.png) и [после](performance/lists/after-390-light-crm-loyalty.png), [бонусы до](performance/lists/before-1440-dark-crm-bonuses.png) и [после](performance/lists/after-1440-dark-crm-bonuses.png) | FilterBar.sort в скидках, бонусах и finance/types. Enter, стрелка, подтверждение, активное значение после перезагрузки, Escape и фокус на выборе. Скидки проверены также в пустом состоянии |
| settings/service, operations/notifications, network/customers, network/records | Фильтры и Pagination | В аудите за всё время 30 строк, «Далее», перезагрузка, «Назад» возвращает те же ID, пересечений нет. Escape возвращает фокус на audit-options-toggle. Стык источников и выгрузка проверены на тестовой базе |
| operations/clients и finance/passes, certificates | EntityDrawer, DetailPanel, вкладки, редактор, выдача | Enter, Tab, видимый фокус, Shift+Tab, активная вкладка, Escape и фокус на исходной строке. Поиск из 150 символов, очистка, выбор фильтра и повторное открытие, ошибка телефона и сохранение длинного имени. У ограниченного администратора нет ссылки на контакты |
| Оператор, список организаций, контрагенты, филиалы | Карточки, диалог подключения | Обе ширины и темы, клавиатура и возврат фокуса на connect-owner. Отдельно открыты очередь и вкладка лояльности клиента. Длинная очередь и ревизии зарплаты проверены в тестах. В демо нет заполненного сценария зарплаты для этого пользователя |

У клиента на вкладке визитов и сертификата на вкладке истории проверены 599–601, 639–641, 671–673, 759–761 px. Экранные проверки относятся к изменённым таблицам и общим контролам. Полный обход всех состояний, ролей и устранение старых повторных заголовков остаются в этапе 8.

## Этап 3 · Сущности и возврат

[Отчёт](03-report.md) · [Результаты браузера](performance/navigation-browser.json). Синтетическое демо, префикс /admin/organizations/3/, владелец. Chromium 390×844 и 1440×900, светлая и тёмная темы, дополнительно 767 и 768. Ширина документа не превышала окно. Использованы эталоны расписания этапа 1.

| Маршрут и исходное расхождение | Компонент и проверка после переноса |
| --- | --- |
| branches/1/personal-schedule?day=2026-12-17&series=30&record=147&record_kind=personal, раньше URL клиента содержал адрес родителя | EntityTrail, Enter по имени, продукты, абонемент 1, история, reload, Escape дважды. Фокус у выдачи, затем у имени. Визит 61 из участника, вкладки и возврат к дате |
| branches/1/groups?day=2026-12-22&series=49, фильтр оставался в сокете | GroupsLive, TableCollection. Дата 196, Back к серии и Forward к дате. Фильтры тренера и пространства, адрес и вкладки проверены также в ProGroupScheduleTest |
| branches/1/journal?day=2026-12-17&view=list и operations/clients?branch=1&client=1, две версии окна визита | VisitSheet. Enter на событии 61, Tab, Shift+Tab, Escape и возврат к событию. Из клиента и обратно фокус на ссылке визита. В списке клиентов позиция последней строки до и после закрытия 694 и 694 px на телефоне, 706 и 706 px на широком экране |
| network/services?branch=1&service_info=3 → settings/services, терялась карточка | StudioLive и StaffProfileLive. Профиль назначенного исполнителя, Назад к услуге с фокусом на имени, Escape к исходной строке |
| finance/passes?branch=1 и operations/clients?branch=1&client=1&tab=contacts | Соседние формы. Поиск, ArrowDown и Enter в выборе клиента, фильтр после обновления, Escape из выдачи и фокус на кнопке. Ошибка телефона, длинное имя из 150 символов сохранено в форме. Администратор без вкладки контактов проверен отдельно на обеих ширинах, включая выдачи и сертификаты |

## Этап 4 · Защита редакторов

[Протокол](04-report.md). Справочники сети, клиент, даты группового и персонального расписания, заметки, визит, его оплата и окна журнала. Исходное расхождение — предупреждение после возврата исходного текста, отдельные обработчики Back и Escape.

Приняты 4.1–4.4. [Проверки Chromium](performance/editors-browser.json) и [повторяемая проверка фокуса и Back](performance/editor-browser.cjs).

## Этап 5 · Сессия и полномочия

[Отчёт](05-report.md) · [проверка Chrome](performance/access-browser.cjs) · [результат](performance/access-browser.json). Префикс /admin/organizations/3/. Разметка и темы без изменений.

| Маршрут | Роль, размеры и темы | До и после |
| --- | --- | --- |
| network/team, branches/1/journal?day=2026-12-17&view=list | Владелец Pro, 390×844, 1440×900, 639/640/641×900, светлая и тёмная | Смена аккаунта оставляла форму при отмене beforeunload. Отдельный тест двух вкладок подтвердил уход на вход без запроса. Обычные Escape и Back сохранили предупреждение, возврат фокуса и ошибку пустой заметки |
| branches/1/groups и branches/1/personal-schedule с day=2026-12-17, finance/passes?branch=1 | Тот же набор владельца | Общий допуск вместо локального. Создание, доступное имя, Enter, стрелка, Escape меню и диалога, фокус на источнике. Фильтры выдач доступны. Отключение блока проверено в LiveViewTest |
| operations/clients?branch=1&client=1&tab=notes, network/branches | Клиент у владельца на пяти ширинах. Оба маршрута у администратора на 390 и 1440 в обеих темах | Прямая ссылка и перезагрузка, длинный ввод, Tab и Shift+Tab, возврат в поле, очистка. У администратора нет редактора создания филиала |

## 6 · История и форматы

| Маршруты | До | Проверка |
| --- | --- | --- |
| groups, personal-schedule, visits, settings/service?section=audit | Разная разметка, автор и локальное время | [6.2](06-report.md) |
| finance/passes, finance/certificates, clients → loyalty | Без автора, ссылка по текущему филиалу | [6.3](06-report.md) |

## Этап 7 · регрессия после декомпозиции

[Сценарий](performance/modules-browser.cjs) и [68 открытий](performance/modules-browser.json), Chrome 156, синтетическая организация 3. Шаблоны и компоненты отображения не заменялись. Сравнение с [эталоном](performance/reference) функциональное. Ширины 390 и 1440 в двух темах, дополнительно для владельца 639, 640, 641.

| Путь от /admin/organizations/3/ | Роль и результат |
|---|---|
| branches/1/journal?day=2026-12-17&view=list&color=space | Владелец и администратор. Открытие события 61 с Enter, Tab и Shift+Tab, Escape, фокус на том же событии, цвет сохранён |
| online-booking | Обе роли. Раздел и панель доступны. Права на черновик и выпуск проверены в LiveView |
| network/services, branches/1/journal?day=2026-12-17&mode=windows | Владелец. Панель, фильтры и журнал доступны |
| branches/1/groups?day=2026-12-22&record_kind=group&record=196&record_tab=history | Владелец. История занятия открылась повторно при перезагрузке |
| branches/1/personal-schedule?day=2026-12-17 | Владелец. Открытие редактора и выбора, ArrowDown, Escape возвращает фокус к выбору, второе закрытие возвращает его к созданию |

Горизонтальное переполнение документа во всех записях 0 px. Визуальный обход остальных состояний и замена компонентов относятся к этапу 8.

<a id="visual-8"></a>
## Этап 8 · фактическая матрица

[Расхождения по группам, проверка и возврат](08-report.md) · [Сценарии клавиатуры](performance/visual-actions.txt) · [Сравнение расписания](performance/visual-reference.tsv). Сверены все шаблоны live из router.ex. 123 открытия, 861 сочетание состояния и ширины. В каждой строке проверены Tab, Shift+Tab, обновление и отсутствие горизонтальной прокрутки страницы при 390, 639, 640, 641 и 1440 px. Две крайние ширины проверены при обоих предпочтениях темы. На страницах без переключателя сохраняется оформление самой формы. Отказы отмечены отдельно от доступных разделов.

Префикс относительных адресов — `/admin/organizations/3/`. Владелец и администратор работают в Sorella Pro. Для каждой группы в отчёте приведены проверки ошибок и возврата на характерных маршрутах, их названия совпадают с протоколом действий. Запись «Общий вид» означает, что отдельная переделка экрана не потребовалась. Вывод идёт через существующий компонент или его обновлённый общий стиль.

| Задача | Адрес и состояние | Роль | Компонент или сценарий | Результат | Проверка |
| --- | --- | --- | --- | --- | --- |
| 8.1 | `branches/1/groups?day=2026-12-17` | Владелец | GroupsLive / DetailPanel | Общий вид | [visual · 1](performance/visual.jsonl#L1) |
| 8.1 | `branches/1/personal-schedule?day=2026-12-17` | Владелец | GroupsLive / DetailPanel | Общий вид | [visual · 2](performance/visual.jsonl#L2) |
| 8.1 | `branches/1/journal?day=2026-12-17` | Владелец | Календарь / VisitSheet | Общий вид | [visual · 3](performance/visual.jsonl#L3) |
| 8.1 | `branches/1/journal?day=2026-12-17&mode=windows` | Владелец | Календарь / VisitSheet | Общий вид | [visual · 4](performance/visual.jsonl#L4) |
| 8.1 | `visits/61?branch=1` | Владелец | Календарь / VisitSheet | Общий вид | [visual · 5](performance/visual.jsonl#L5) |
| 8.1 | `branches/1/day-overview?branch=1` | Владелец | Календарь / VisitSheet | Общий вид | [visual · 6](performance/visual.jsonl#L6) |
| 8.1 | `operations/windows?branch=1` | Владелец | Availability | Общий вид | [visual · 7](performance/visual.jsonl#L7) |
| 8.1 | `branches/1/groups?day=2026-12-17` | Администратор | GroupsLive / DetailPanel | Общий вид | [visual · 101](performance/visual.jsonl#L101) |
| 8.1 | `branches/1/groups?day=2026-12-22&record_kind=group&record=196&record_tab=history` | Владелец | GroupsLive / DetailPanel | Общий вид | [visual-extra · 1](performance/visual-extra.jsonl#L1) |
| 8.1 | `branches/1/personal-schedule?day=2026-12-17&schedule=1` | Владелец | GroupsLive / DetailPanel | Общий вид | [visual-extra · 2](performance/visual-extra.jsonl#L2) |
| 8.2 | `operations/clients?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual · 8](performance/visual.jsonl#L8) |
| 8.2 | `operations/clients?branch=1&q=ZZZZZ` | Владелец | FilterBar.empty | Сброс · reset | [visual · 9](performance/visual.jsonl#L9) |
| 8.2 | `operations/clients?branch=1&client=1&tab=notes` | Владелец | CustomerCard | Общий вид | [visual · 10](performance/visual.jsonl#L10) |
| 8.2 | `operations/waitlist?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual · 11](performance/visual.jsonl#L11) |
| 8.2 | `operations/notifications?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual · 12](performance/visual.jsonl#L12) |
| 8.2 | `crm/categories?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual · 13](performance/visual.jsonl#L13) |
| 8.2 | `crm/segments?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual · 14](performance/visual.jsonl#L14) |
| 8.2 | `crm/segments?branch=1&name=ZZZZZ` | Владелец | FilterBar.empty | Сброс · reset | [visual · 15](performance/visual.jsonl#L15) |
| 8.2 | `crm/funnel?branch=1` | Владелец | Этапы / FilterBar | Общий вид | [visual · 16](performance/visual.jsonl#L16) |
| 8.2 | `crm/funnel?branch=1&name=ZZZZZ` | Владелец | FilterBar.empty | Сброс · reset | [visual · 17](performance/visual.jsonl#L17) |
| 8.2 | `crm/campaigns?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual · 18](performance/visual.jsonl#L18) |
| 8.2 | `network/advertising/conversions?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual · 19](performance/visual.jsonl#L19) |
| 8.2 | `network/advertising/sources?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual · 20](performance/visual.jsonl#L20) |
| 8.2 | `network/advertising/connections?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual · 21](performance/visual.jsonl#L21) |
| 8.2 | `advertising/conversions?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual · 22](performance/visual.jsonl#L22) |
| 8.2 | `operations/clients?branch=1` | Администратор | FilterBar / DataTable | Общий вид | [visual · 102](performance/visual.jsonl#L102) |
| 8.2 | `operations/clients?branch=1&exchange=1` | Владелец | FilterBar / DataTable | Общий вид | [visual-extra · 3](performance/visual-extra.jsonl#L3) |
| 8.2 | `operations/visit_exchange?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual-extra · 4](performance/visual-extra.jsonl#L4) |
| 8.2 | `operations/audit?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual-extra · 5](performance/visual-extra.jsonl#L5) |
| 8.2 | `advertising/connections?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual-extra · 6](performance/visual-extra.jsonl#L6) |
| 8.2 | `advertising/sources?branch=1` | Владелец | FilterBar / DataTable | Общий вид | [visual-extra · 7](performance/visual-extra.jsonl#L7) |
| 8.3 | `/admin` | Владелец | AdminFields | Переход в network/overview | [visual · 23](performance/visual.jsonl#L23) |
| 8.3 | `/admin/organizations/3` | Владелец | AdminFields | Общий вид | [visual · 24](performance/visual.jsonl#L24) |
| 8.3 | `network?branch=1` | Владелец | AdminFields | Переход в network/overview | [visual · 25](performance/visual.jsonl#L25) |
| 8.3 | `network/branches?branch=1` | Владелец | BranchSection | Общий вид | [visual · 26](performance/visual.jsonl#L26) |
| 8.3 | `network/branches?branch=1&add_branch=1` | Владелец | BranchSection | Два входа · panels | [visual · 27](performance/visual.jsonl#L27) |
| 8.3 | `network/settings?branch=1` | Владелец | AdminFields | Общий вид | [visual · 28](performance/visual.jsonl#L28) |
| 8.3 | `network/settings/profile?branch=1` | Владелец | AdminFields | Общий вид | [visual · 29](performance/visual.jsonl#L29) |
| 8.3 | `network/services/categories?branch=1` | Владелец | AdminFields | Переход в settings/categories | [visual · 30](performance/visual.jsonl#L30) |
| 8.3 | `network/services?branch=1` | Владелец | AdminFields | Переход в settings/services | [visual · 31](performance/visual.jsonl#L31) |
| 8.3 | `network/team?branch=1` | Владелец | AdminFields | Общий вид | [visual · 32](performance/visual.jsonl#L32) |
| 8.3 | `network/team/roles?branch=1` | Владелец | AdminFields | Отказ без policy_admin | [visual · 33](performance/visual.jsonl#L33) |
| 8.3 | `network/team/1?branch=1` | Владелец | AdminFields | Общий вид | [visual · 34](performance/visual.jsonl#L34) |
| 8.3 | `settings?branch=1` | Владелец | AdminFields | Общий вид | [visual · 35](performance/visual.jsonl#L35) |
| 8.3 | `settings/service?branch=1` | Владелец | AdminFields | Общий вид | [visual · 36](performance/visual.jsonl#L36) |
| 8.3 | `settings/branches?branch=1` | Владелец | AdminFields | Общий вид | [visual · 37](performance/visual.jsonl#L37) |
| 8.3 | `settings/categories?branch=1` | Владелец | AdminFields | Общий вид | [visual · 38](performance/visual.jsonl#L38) |
| 8.3 | `settings/services?branch=1` | Владелец | AdminFields | Общий вид | [visual · 39](performance/visual.jsonl#L39) |
| 8.3 | `settings/services?branch=1&q=ZZZZZ` | Владелец | FilterBar.empty | Сброс · reset | [visual · 40](performance/visual.jsonl#L40) |
| 8.3 | `settings/promotions?branch=1` | Владелец | AdminFields | Общий вид | [visual · 41](performance/visual.jsonl#L41) |
| 8.3 | `settings/schedule?branch=1` | Владелец | AdminFields | Общий вид | [visual · 42](performance/visual.jsonl#L42) |
| 8.3 | `branches/1/staff/1?branch=1` | Владелец | AdminFields | Общий вид | [visual · 43](performance/visual.jsonl#L43) |
| 8.3 | `branches/1/work-schedule?branch=1` | Владелец | AdminFields | Общий вид | [visual · 44](performance/visual.jsonl#L44) |
| 8.3 | `network/records?branch=1` | Владелец | NetworkRecordsLive | Сводный список | [visual · 45](performance/visual.jsonl#L45) |
| 8.3 | `network/customers?branch=1` | Владелец | NetworkRecordsLive | Сводный список | [visual · 46](performance/visual.jsonl#L46) |
| 8.3 | `network/customer-history?branch=1&customer=1&all_dates=1` | Владелец | AdminFields | Общий вид | [visual · 47](performance/visual.jsonl#L47) |
| 8.3 | `network/services?location=1` | Владелец | AdminFields | Переход в settings/services | [visual · 48](performance/visual.jsonl#L48) |
| 8.3 | `network/team/members/7?branch=1` | Владелец | AdminFields | Общий вид | [visual · 49](performance/visual.jsonl#L49) |
| 8.3 | `network/team/roles?branch=1` | Администратор | AdminFields | Отказ без policy_admin | [visual · 103](performance/visual.jsonl#L103) |
| 8.3 | `settings/team?branch=1` | Владелец | AdminFields | Переход в network/team | [visual-extra · 8](performance/visual-extra.jsonl#L8) |
| 8.3 | `settings/rules?branch=1` | Владелец | AdminFields | Переход в online-booking/availability | [visual-extra · 9](performance/visual-extra.jsonl#L9) |
| 8.3 | `network/branches?branch=1&edit_branch=1&panel=spaces` | Владелец | BranchSection | Порядок · keys | [visual-extra · 10](performance/visual-extra.jsonl#L10) |
| 8.3 | `settings/services?branch=1&service_info=1` | Владелец | EntityDrawer | Общий вид | [visual-extra · 11](performance/visual-extra.jsonl#L11) |
| 8.4 | `finance/payments?branch=1` | Владелец | DataTable / FilterBar | Период · panels | [visual · 50](performance/visual.jsonl#L50) |
| 8.4 | `finance/payments?branch=1&all_dates=1` | Владелец | DataTable / FilterBar | Период · panels | [visual · 51](performance/visual.jsonl#L51) |
| 8.4 | `finance/cash?branch=1` | Владелец | DataTable / FilterBar | Общий вид | [visual · 52](performance/visual.jsonl#L52) |
| 8.4 | `finance/receipts?branch=1` | Владелец | DataTable / FilterBar | Общий вид | [visual · 53](performance/visual.jsonl#L53) |
| 8.4 | `finance/checkout?branch=1` | Владелец | DataTable / FilterBar | Общий вид | [visual · 54](performance/visual.jsonl#L54) |
| 8.4 | `finance/types?branch=1&kind=pass` | Владелец | DataTable / FilterBar | Общий вид | [visual · 55](performance/visual.jsonl#L55) |
| 8.4 | `finance/types?branch=1&kind=certificate` | Владелец | DataTable / FilterBar | Общий вид | [visual · 56](performance/visual.jsonl#L56) |
| 8.4 | `finance/passes?branch=1` | Владелец | DataTable / FilterBar | Общий вид | [visual · 57](performance/visual.jsonl#L57) |
| 8.4 | `finance/certificates?branch=1` | Владелец | DataTable / FilterBar | Общий вид | [visual · 58](performance/visual.jsonl#L58) |
| 8.4 | `crm/loyalty?branch=1` | Владелец | DataTable / FilterBar | Поиск без дубля | [visual · 59](performance/visual.jsonl#L59) |
| 8.4 | `crm/loyalty?branch=1&name=ZZZZZ` | Владелец | FilterBar.empty | Сброс · reset | [visual · 60](performance/visual.jsonl#L60) |
| 8.4 | `crm/bonuses?branch=1` | Владелец | DataTable / FilterBar | Поиск без дубля | [visual · 61](performance/visual.jsonl#L61) |
| 8.4 | `crm/bonuses?branch=1&name=ZZZZZ` | Владелец | FilterBar.empty | Сброс · reset | [visual · 62](performance/visual.jsonl#L62) |
| 8.4 | `loyalty?branch=1` | Владелец | DataTable / FilterBar | Общий вид | [visual · 63](performance/visual.jsonl#L63) |
| 8.4 | `network/loyalty/promotions?branch=1` | Владелец | DataTable / FilterBar | Переход в settings/promotions | [visual · 64](performance/visual.jsonl#L64) |
| 8.4 | `network/loyalty/pass?branch=1` | Владелец | DataTable / FilterBar | Переход в finance/types | [visual · 65](performance/visual.jsonl#L65) |
| 8.4 | `network/loyalty/certificate?branch=1` | Владелец | DataTable / FilterBar | Переход в finance/types | [visual · 66](performance/visual.jsonl#L66) |
| 8.4 | `network/settings/payments?branch=1` | Владелец | DataTable / FilterBar | Общий вид | [visual · 67](performance/visual.jsonl#L67) |
| 8.4 | `network/payments?branch=1` | Владелец | DataTable / FilterBar | Общий вид | [visual · 68](performance/visual.jsonl#L68) |
| 8.4 | `network/overview?branch=1` | Владелец | DataTable / FilterBar | Общий вид | [visual · 69](performance/visual.jsonl#L69) |
| 8.4 | `network/analytics/network?branch=1` | Владелец | ReportWorkspace | Общий вид | [visual · 70](performance/visual.jsonl#L70) |
| 8.4 | `network/analytics/staff?branch=1` | Владелец | ReportWorkspace | Общий вид | [visual · 71](performance/visual.jsonl#L71) |
| 8.4 | `network/payroll_rules?branch=1` | Владелец | DataTable / FilterBar | Модуль отключён | [visual · 72](performance/visual.jsonl#L72) |
| 8.4 | `reports/branch_report?branch=1` | Владелец | ReportWorkspace | Период · panels | [visual · 73](performance/visual.jsonl#L73) |
| 8.4 | `reports/network_report?branch=1` | Владелец | ReportWorkspace | Общий вид | [visual · 74](performance/visual.jsonl#L74) |
| 8.4 | `reports/payroll_calculation?branch=1` | Владелец | ReportWorkspace | Модуль отключён | [visual · 75](performance/visual.jsonl#L75) |
| 8.4 | `reports/payroll_rules?branch=1` | Владелец | ReportWorkspace | Модуль отключён | [visual · 76](performance/visual.jsonl#L76) |
| 8.4 | `reports/payroll_history?branch=1` | Владелец | ReportWorkspace | Модуль отключён | [visual · 77](performance/visual.jsonl#L77) |
| 8.4 | `finance/cash?branch=1` | Администратор | DataTable / FilterBar | Общий вид | [visual · 104](performance/visual.jsonl#L104) |
| 8.4 | `finance/passes?branch=1&detail=1&tab=history` | Владелец | DataTable / FilterBar | Общий вид | [visual-extra · 12](performance/visual-extra.jsonl#L12) |
| 8.4 | `finance/certificates?branch=1&detail=1&tab=history` | Владелец | DataTable / FilterBar | Общий вид | [visual-extra · 13](performance/visual-extra.jsonl#L13) |
| 8.4 | `reports/personal_stats?branch=1` | Владелец | ReportWorkspace | Только свои визиты | [visual-extra · 14](performance/visual-extra.jsonl#L14) |
| 8.5 | `online-booking?branch=1` | Владелец | Publication / Studio | Общий вид | [visual · 78](performance/visual.jsonl#L78) |
| 8.5 | `online-booking?form=1&branch=1&tab=scenario` | Владелец | Publication / Studio | Общий вид | [visual · 79](performance/visual.jsonl#L79) |
| 8.5 | `online-booking?form=1&branch=1&tab=preview` | Владелец | Publication / Studio | Общий вид | [visual · 80](performance/visual.jsonl#L80) |
| 8.5 | `booking-preview/1` | Владелец | BookingPreview | Общий вид | [visual · 81](performance/visual.jsonl#L81) |
| 8.5 | `online-booking/availability?branch=1` | Владелец | Publication / Studio | Общий вид | [visual · 82](performance/visual.jsonl#L82) |
| 8.5 | `online-booking/release?branch=1` | Владелец | Publication / Studio | Общий вид | [visual · 83](performance/visual.jsonl#L83) |
| 8.5 | `network/channels/site?branch=1` | Владелец | AdminFields | Общий вид | [visual · 84](performance/visual.jsonl#L84) |
| 8.5 | `network/channels/app?branch=1` | Владелец | AdminFields | Общий вид | [visual · 85](performance/visual.jsonl#L85) |
| 8.5 | `/operator` | Оператор | OperatorLive | Общий вид | [visual · 86](performance/visual.jsonl#L86) |
| 8.5 | `/operator/counterparties` | Оператор | OperatorLive | Общий вид | [visual · 87](performance/visual.jsonl#L87) |
| 8.5 | `/operator/counterparties/13` | Оператор | OperatorLive | Общий вид | [visual · 88](performance/visual.jsonl#L88) |
| 8.5 | `/operator/integrations` | Оператор | OperatorLive | Общий вид | [visual · 89](performance/visual.jsonl#L89) |
| 8.5 | `/operator/organizations/3` | Оператор | OperatorLive | Общий вид | [visual · 90](performance/visual.jsonl#L90) |
| 8.5 | `/operator/organizations/3/payment-stores` | Оператор | OperatorLive | Общий вид | [visual · 91](performance/visual.jsonl#L91) |
| 8.5 | `/operator/organizations/3/site` | Оператор | OperatorLive | Общий вид | [visual · 92](performance/visual.jsonl#L92) |
| 8.5 | `/operator/organizations/3/site/editor` | Оператор | OperatorLive | Общий вид | [visual · 93](performance/visual.jsonl#L93) |
| 8.5 | `/admin/sign-in` | Гость | WorkplaceController | Общий вид | [visual · 94](performance/visual.jsonl#L94) |
| 8.5 | `/admin/password` | Гость | WorkplaceController | Общий вид | [visual · 95](performance/visual.jsonl#L95) |
| 8.5 | `/admin/register` | Гость | WorkplaceController | Общий вид | [visual · 96](performance/visual.jsonl#L96) |
| 8.5 | `/operator/sign-in` | Гость | WorkplaceController | Общий вид | [visual · 97](performance/visual.jsonl#L97) |
| 8.5 | `/operator/password` | Гость | WorkplaceController | Общий вид | [visual · 98](performance/visual.jsonl#L98) |
| 8.5 | `/operator/register` | Гость | WorkplaceController | Общий вид | [visual · 99](performance/visual.jsonl#L99) |
| 8.5 | `/public/sorella-space/form` | Гость | FormController | 404 для чужого хоста | [visual · 100](performance/visual.jsonl#L100) |
| 8.5 | `online-booking?branch=1` | Администратор | Publication / Studio | Общий вид | [visual · 105](performance/visual.jsonl#L105) |
| 8.5 | `/operator/drafts/1` | Оператор | OperatorLive | Нет доступного черновика | [visual-extra · 15](performance/visual-extra.jsonl#L15) |
| 8.5 | `/operator?owner_setup=1` | Оператор | OperatorLive | Общий вид | [visual-extra · 16](performance/visual-extra.jsonl#L16) |
| 8.5 | `/admin/invite` | Гость | WorkplaceController | Без приглашения или сессии | [visual-extra · 17](performance/visual-extra.jsonl#L17) |
| 8.5 | `/admin/initial-password` | Гость | WorkplaceController | Без приглашения или сессии | [visual-extra · 18](performance/visual-extra.jsonl#L18) |
| 8.5 | `sorella-space.example.test/form` и `?embed=modal` | Гость | PublicPage / BookingEmbed | Страница, iframe, custom и floating, Escape | [guest](performance/visual-actions.txt) |

**Особые маршруты.** Корень домена, /form, /public/:slug/form, /public/:slug/f/:form_slug, /f/:form_slug, /:branch_path и варианты /l/:booking_link выбирают одну гостевую поверхность с разными правилами адресации. Положительная проверка в браузере на подтверждённом домене, [проверка адресов и истории](../../test/channels/public_booking_forms_test.exs) на тестовых данных. Служебные POST входа, подтверждения, приглашения, смены языка и переключения сессии обрабатывают действия. У них нет самостоятельной вёрстки. Токены не выпускались на демо. Изолированная проверка через [тесты доступа](../../test/workplace/workplace_access_test.exs).

**Вне визуального обхода.** Аватары, медиа, каталог, availability, календарные фиды, выгрузки, ready, проверка домена, API авторизации и истории гостя, webhooks, платёжный статус и OPTIONS возвращают файлы, данные или служебный ответ. Переходы по одноразовым билетам, OAuth и подтверждения платежей требуют внешнего состояния. Проверка через группы channels и payments. Реальные отправки и страницы внешних сервисов исключены.
