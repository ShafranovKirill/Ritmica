# Этап 3 · Первый запуск и возвращение к настройке

25 декабря 2026 · [Требования](../../../../docs/specs/cabinet-ux-spec.md#s03) · [Все этапы](../README.md) · [Образец в Pen](../../../design/cabinet-ux.pen)

У владельца после первого входа открывалась отдельная форма или журнал. По ним было трудно понять, какие шаги уже выполнили коллеги и что осталось сделать в выбранной локации.

В [панели «Начало работы»](../../../../lib/ritmica_web/live/workplace/setup_panel.ex) использованы образцы «Статус и причина» и «Панель кабинета» из Pen. Из [DS01–08](../../../research-notes/dikidi/first.md) взята последовательность настройки услуги и времени, из [VT01](../../../vivacrm/Экраны/01-первый-вход/README.md) и VT02–04 — разделение первого входа и назначения на рабочее место. В Ritmica владельца подключает платформа, сотрудник регистрируется по приглашению. Формы открываются из одного следующего шага. Для Master пропускаются создание команды и график Pro.

### Как читаются статусы

- [Каталог](../../../../lib/ritmica/catalog/setup_catalog.ex) и [доступность](../../../../lib/ritmica/scheduling/setup_availability.ex) проверяются при открытии панели. Список шагов не хранит собственных отметок. Фото и описание можно добавить позже.
- Для ручной записи выбран горизонт в семь дней с сегодняшнего дня по часовому поясу локации. Отсутствие времени в этом интервале не исключает более поздние смены. [Расчёт времени](../../../../lib/ritmica/scheduling/booking_week.ex) использует существующие правила расписания.
- Для онлайн-записи показаны отключённый модуль или необходимость проверки. Состояние компании не подтверждает доступность отдельного адреса. Проверка публикации локации остаётся в [этапе 6](../../../../docs/specs/cabinet-ux-spec.md#s06).

## Переходы и регрессии

В [настройках](../../../../lib/ritmica_web/components/settings_overview.ex) вход доступен владельцу. [Выбор рабочего места](../../../../lib/ritmica_web/live/workplace/workplace_picker_live.ex) различает пустую компанию, отсутствие назначения, недоступную локацию и ошибку чтения. Регистрация по приглашению использует прежнюю проверку почты. Оформление входа ограничено рабочим кабинетом.

[SetupNavigation](../../../../lib/ritmica_web/live/workplace/setup_navigation.ex) передаёт `via=setup` в существующие формы. После создания локации возврат ведёт к созданному месту, после отказа от создания сохраняется исходное место. Сотрудников и услуги выбирает владелец, переносов прав и смен нет. Для журнала изменён только возврат из редакторов окна и группового расписания при входе из панели. Прежняя подсказка, разметка сетки и формы визитов сохранены.

На ревью исправлены выбор категории из другой локации, переход к скрытой общей услуге, сохранение контекста второй локации и очистка старых данных при сбое загрузки. На телефоне поправили шапку и контраст логотипа. В профиле Master убрали преждевременную отметку готовности рабочего места.

## Проверки

На тестовых данных [LiveView](../../../../test/workplace/workplace_access_test.exs) после создания услуги проверены вчерашняя смена, будущая смена в другой локации, отключённый модуль и повторное открытие из настроек после добавления смены коллегой. [Тест группы](../../../../test/workplace/owner_setup_test.exs) проверяет готовность до создания занятия, при свободном месте и после его заполнения.

В [Chrome](../../../../test/browser/owner_setup.mjs) проверены переход с клавиатуры к регистрации, первая ошибка профиля и сохранение без фото, выбор локации с длинным названием, закрытие списка и диалога по Escape, возврат фокуса, вход через настройки и отказ сотруднику в панели владельца. Защищённые сценарии проверены через [workplace_test.exs](../../../../test/browser/workplace_test.exs). При параллельной подготовке тестовых баз возникла взаимная блокировка PostgreSQL. При последовательном запуске все шесть браузерных тестов прошли. Полный CI, нагрузочные замеры и отдельный подсчёт SQL-запросов не проводились.

Профильный прогон дал 122 теста без ошибок. Форматирование, компиляция со строгими предупреждениями, матрица CI и проверка пробелов прошли. Для воспроизведения освободить порт 4000 перед Chrome. Запускать по очереди в одной тестовой среде.

```bash
export MIX_ENV=test POSTGRES_PORT=32768 POSTGRES_DB=ritmica_test
mix format --check-formatted
mix compile --warnings-as-errors
elixir scripts/test_groups.exs matrix
mix test --max-cases 1 test/scheduling/availability_test.exs test/channels/master_pro_acceptance_test.exs test/channels/publication_workplace_test.exs test/workplace/entity_navigation_test.exs test/workplace/visual_rules_test.exs test/catalog/studio_workplace_test.exs test/workplace/workspace_catalog_test.exs test/workplace/owner_setup_test.exs test/workplace/workplace_access_test.exs test/workplace/network_workspace_test.exs
RITMICA_BROWSER=1 mix test test/browser/owner_setup_test.exs test/browser/workplace_test.exs
git diff --check
```

## Сравнение в Chrome

Исходные кадры сняты из локальной сборки `17c25197`. В обеих сериях использованы синтетические данные `ritmica_test`, окно 1440×900 или 390×844 и масштаб 1. У прежних экранов входа и регистрации оформление одинаково при обеих системных темах. В адресах ниже `:org` и `:location` обозначают идентификаторы тестовых записей.

<a id="sign-in"></a>

### Вход в кабинет

Маршрут обеих версий — `/panel/sign-in`. Гость без сессии. Раньше ссылка в шапке называлась «Регистрация». Теперь она указывает, что требуется приглашение.

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Вход в кабинет · до](before/sign-in-light-1440.jpg)](before/sign-in-light-1440.jpg) | [![Вход в кабинет · после](after/sign-in-light-1440.jpg)](after/sign-in-light-1440.jpg) |
| 1440 · тёмная | [![Вход в кабинет · до](before/sign-in-dark-1440.jpg)](before/sign-in-dark-1440.jpg) | [![Вход в кабинет · после](after/sign-in-dark-1440.jpg)](after/sign-in-dark-1440.jpg) |
| 390 · светлая | [![Вход в кабинет · до](before/sign-in-light-390.jpg)](before/sign-in-light-390.jpg) | [![Вход в кабинет · после](after/sign-in-light-390.jpg)](after/sign-in-light-390.jpg) |
| 390 · тёмная | [![Вход в кабинет · до](before/sign-in-dark-390.jpg)](before/sign-in-dark-390.jpg) | [![Вход в кабинет · после](after/sign-in-dark-390.jpg)](after/sign-in-dark-390.jpg) |

<a id="invitation"></a>

### Регистрация по приглашению

Маршрут обеих версий — `/panel/register`. Гость на шаге ввода почты. Новый экран связывает этот шаг с рабочим приглашением.

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Регистрация по приглашению · до](before/invitation-light-1440.jpg)](before/invitation-light-1440.jpg) | [![Регистрация по приглашению · после](after/invitation-light-1440.jpg)](after/invitation-light-1440.jpg) |
| 1440 · тёмная | [![Регистрация по приглашению · до](before/invitation-dark-1440.jpg)](before/invitation-dark-1440.jpg) | [![Регистрация по приглашению · после](after/invitation-dark-1440.jpg)](after/invitation-dark-1440.jpg) |
| 390 · светлая | [![Регистрация по приглашению · до](before/invitation-light-390.jpg)](before/invitation-light-390.jpg) | [![Регистрация по приглашению · после](after/invitation-light-390.jpg)](after/invitation-light-390.jpg) |
| 390 · тёмная | [![Регистрация по приглашению · до](before/invitation-dark-390.jpg)](before/invitation-dark-390.jpg) | [![Регистрация по приглашению · после](after/invitation-dark-390.jpg)](after/invitation-dark-390.jpg) |

<a id="pending-master"></a>

### Профиль нового мастера

Маршрут обеих версий — `/panel/companies/:org`. Владелец Master, «Мастерская движения». Раньше открывалась форма данных компании. Теперь рядом с формой видна последовательность шагов мастера.

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Профиль нового мастера · до](before/pending-master-light-1440.jpg)](before/pending-master-light-1440.jpg) | [![Профиль нового мастера · после](after/pending-master-light-1440.jpg)](after/pending-master-light-1440.jpg) |
| 1440 · тёмная | [![Профиль нового мастера · до](before/pending-master-dark-1440.jpg)](before/pending-master-dark-1440.jpg) | [![Профиль нового мастера · после](after/pending-master-dark-1440.jpg)](after/pending-master-dark-1440.jpg) |
| 390 · светлая | [![Профиль нового мастера · до](before/pending-master-light-390.jpg)](before/pending-master-light-390.jpg) | [![Профиль нового мастера · после](after/pending-master-light-390.jpg)](after/pending-master-light-390.jpg) |
| 390 · тёмная | [![Профиль нового мастера · до](before/pending-master-dark-390.jpg)](before/pending-master-dark-390.jpg) | [![Профиль нового мастера · после](after/pending-master-dark-390.jpg)](after/pending-master-dark-390.jpg) |

<a id="pending-pro"></a>

### Профиль новой компании

Маршрут обеих версий — `/panel/companies/:org`. Владелец Pro, «Студия движения». Форма стала первым шагом продолжения настройки.

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Профиль новой компании · до](before/pending-pro-light-1440.jpg)](before/pending-pro-light-1440.jpg) | [![Профиль новой компании · после](after/pending-pro-light-1440.jpg)](after/pending-pro-light-1440.jpg) |
| 1440 · тёмная | [![Профиль новой компании · до](before/pending-pro-dark-1440.jpg)](before/pending-pro-dark-1440.jpg) | [![Профиль новой компании · после](after/pending-pro-dark-1440.jpg)](after/pending-pro-dark-1440.jpg) |
| 390 · светлая | [![Профиль новой компании · до](before/pending-pro-light-390.jpg)](before/pending-pro-light-390.jpg) | [![Профиль новой компании · после](after/pending-pro-light-390.jpg)](after/pending-pro-light-390.jpg) |
| 390 · тёмная | [![Профиль новой компании · до](before/pending-pro-dark-390.jpg)](before/pending-pro-dark-390.jpg) | [![Профиль новой компании · после](after/pending-pro-dark-390.jpg)](after/pending-pro-dark-390.jpg) |

<a id="new-pro"></a>

### Компания без локации

Владелец Pro, «Студия дыхания», сохранил профиль. Раньше `/panel` открывал общий диалог на `/panel/companies/:org/network/locations?add_branch=1`. На новой панели `/panel/companies/:org?setup=1` диалог открывается по действию «Создать локацию».

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Компания без локации · до](before/new-pro-light-1440.jpg)](before/new-pro-light-1440.jpg) | [![Компания без локации · после](after/new-pro-light-1440.jpg)](after/new-pro-light-1440.jpg) |
| 1440 · тёмная | [![Компания без локации · до](before/new-pro-dark-1440.jpg)](before/new-pro-dark-1440.jpg) | [![Компания без локации · после](after/new-pro-dark-1440.jpg)](after/new-pro-dark-1440.jpg) |
| 390 · светлая | [![Компания без локации · до](before/new-pro-light-390.jpg)](before/new-pro-light-390.jpg) | [![Компания без локации · после](after/new-pro-light-390.jpg)](after/new-pro-light-390.jpg) |
| 390 · тёмная | [![Компания без локации · до](before/new-pro-dark-390.jpg)](before/new-pro-dark-390.jpg) | [![Компания без локации · после](after/new-pro-dark-390.jpg)](after/new-pro-dark-390.jpg) |

<a id="master"></a>

### Мастер после сохранения профиля

Владелец Master, «Кабинет Екатерины». Раньше `/panel` открывал `/panel/companies/:org/locations/:location/journal`. На `/panel/companies/:org?setup=1&location=:location` уже видны готовый профиль и следующий шаг создания услуги.

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Мастер после сохранения профиля · до](before/master-light-1440.jpg)](before/master-light-1440.jpg) | [![Мастер после сохранения профиля · после](after/master-light-1440.jpg)](after/master-light-1440.jpg) |
| 1440 · тёмная | [![Мастер после сохранения профиля · до](before/master-dark-1440.jpg)](before/master-dark-1440.jpg) | [![Мастер после сохранения профиля · после](after/master-dark-1440.jpg)](after/master-dark-1440.jpg) |
| 390 · светлая | [![Мастер после сохранения профиля · до](before/master-light-390.jpg)](before/master-light-390.jpg) | [![Мастер после сохранения профиля · после](after/master-light-390.jpg)](after/master-light-390.jpg) |
| 390 · тёмная | [![Мастер после сохранения профиля · до](before/master-dark-390.jpg)](before/master-dark-390.jpg) | [![Мастер после сохранения профиля · после](after/master-dark-390.jpg)](after/master-dark-390.jpg) |

<a id="pro"></a>

### Возвращение после создания услуги

Владелец Pro, «Студия баланса», локация «Центр», услуга назначена, смен ещё нет. Раньше `/panel` открывал `/panel/companies/:org/locations/:location/journal`. Панель `/panel/companies/:org?setup=1&location=:location` показывает выполненные шаги и готовность выбранной локации.

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Возвращение после создания услуги · до](before/pro-light-1440.jpg)](before/pro-light-1440.jpg) | [![Возвращение после создания услуги · после](after/pro-light-1440.jpg)](after/pro-light-1440.jpg) |
| 1440 · тёмная | [![Возвращение после создания услуги · до](before/pro-dark-1440.jpg)](before/pro-dark-1440.jpg) | [![Возвращение после создания услуги · после](after/pro-dark-1440.jpg)](after/pro-dark-1440.jpg) |
| 390 · светлая | [![Возвращение после создания услуги · до](before/pro-light-390.jpg)](before/pro-light-390.jpg) | [![Возвращение после создания услуги · после](after/pro-light-390.jpg)](after/pro-light-390.jpg) |
| 390 · тёмная | [![Возвращение после создания услуги · до](before/pro-dark-390.jpg)](before/pro-dark-390.jpg) | [![Возвращение после создания услуги · после](after/pro-dark-390.jpg)](after/pro-dark-390.jpg) |

<a id="unassigned"></a>

### Сотрудник без карточки исполнителя

Маршрут обеих версий — `/panel/companies/:org`. Сотрудник «Студии баланса» без рабочей карточки. Новый экран объясняет, что для назначения нужно обратиться к владельцу.

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Сотрудник без карточки исполнителя · до](before/unassigned-light-1440.jpg)](before/unassigned-light-1440.jpg) | [![Сотрудник без карточки исполнителя · после](after/unassigned-light-1440.jpg)](after/unassigned-light-1440.jpg) |
| 1440 · тёмная | [![Сотрудник без карточки исполнителя · до](before/unassigned-dark-1440.jpg)](before/unassigned-dark-1440.jpg) | [![Сотрудник без карточки исполнителя · после](after/unassigned-dark-1440.jpg)](after/unassigned-dark-1440.jpg) |
| 390 · светлая | [![Сотрудник без карточки исполнителя · до](before/unassigned-light-390.jpg)](before/unassigned-light-390.jpg) | [![Сотрудник без карточки исполнителя · после](after/unassigned-light-390.jpg)](after/unassigned-light-390.jpg) |
| 390 · тёмная | [![Сотрудник без карточки исполнителя · до](before/unassigned-dark-390.jpg)](before/unassigned-dark-390.jpg) | [![Сотрудник без карточки исполнителя · после](after/unassigned-dark-390.jpg)](after/unassigned-dark-390.jpg) |

<a id="settings"></a>

### Возвращение из настроек

Маршрут обеих версий — `/panel/companies/:org/settings?branch=:location`. Владелец Pro, локация «Центр». На главной настроек появился переход «Начало работы» с сохранением выбранной локации.

| Окно | До | После |
| --- | --- | --- |
| 1440 · светлая | [![Возвращение из настроек · до](before/settings-light-1440.jpg)](before/settings-light-1440.jpg) | [![Возвращение из настроек · после](after/settings-light-1440.jpg)](after/settings-light-1440.jpg) |
| 1440 · тёмная | [![Возвращение из настроек · до](before/settings-dark-1440.jpg)](before/settings-dark-1440.jpg) | [![Возвращение из настроек · после](after/settings-dark-1440.jpg)](after/settings-dark-1440.jpg) |
| 390 · светлая | [![Возвращение из настроек · до](before/settings-light-390.jpg)](before/settings-light-390.jpg) | [![Возвращение из настроек · после](after/settings-light-390.jpg)](after/settings-light-390.jpg) |
| 390 · тёмная | [![Возвращение из настроек · до](before/settings-dark-390.jpg)](before/settings-dark-390.jpg) | [![Возвращение из настроек · после](after/settings-dark-390.jpg)](after/settings-dark-390.jpg) |
