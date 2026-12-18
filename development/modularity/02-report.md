# Владельцы и контроль зависимостей

18.12.2026 · Вход `31d0913`, ветка `codex/athena-modularity`. [Задачи 2.1–2.3](https://app.notion.com/p/43a31ec95e4481fbb85bdf892d16decc) · [ТЗ](https://app.notion.com/p/43a31ec95e44815fbc7fd4529df7c0ae) · [Предыдущая приёмка](01-report.md).

## [x] 2.1. Исходный граф

[Снимок](02/graph.txt) содержит модуль, файл и его прямые цели без ссылок на себя. Получены 505 модулей из lib, включая Mix, вложенные модули, воркеры и реализации Inspect. Между модулями 3 356 направленных пар. Трассировщик различает 9 044 события по источнику, цели и операции, включая ссылки на собственный модуль. [Циклы xref](02/cycles.txt) до и после совпали. Большая компонента содержит 325 файлов, вторая связывает Provider и YooKassa. Отдельный пример обратной связи между областями дают Catalog → Scheduling.Scope и Scheduling.Scope → Catalog.Assignments.

- [Реестр](../../scripts/boundaries/modules.txt) задаёт область, модуль, таблицу Ecto и операции фасада с арностью. Прочерк означает отсутствие таблицы или внешних операций. [Владельцы](../../scripts/boundaries/owners.txt) перечислены в порядке зависимостей. После первого имени идут доступные области. Внутри области разрешены внутренние вызовы. Веб из Core получает только Gettext и ListPage. Вызов Ecto.Adapters.SQL разрешён только Repo.
- [Карта продукта](../../docs/modules/README.md) сохраняет существующие имена. Visits объединяет Scheduling, Bookings, ShiftCancellations и Waitlist. Publication выделена отдельно от Public. Bootstrap запускает приложение. Из явно объявленных типов Core предоставляет непрозрачный OrganizationStorage.t/0, Payments.Provider.operation/0 остаётся внутри Money. У остальных областей нет явного экспорта типов. Схемы не становятся публичными через ссылку на тип.
- [119 таблиц](02/tables.txt) сверены в public и platform после миграций ritmica_test. Включены таблицы связей, маршрутов и SQL без схем Ecto, служебные таблицы Oban и Ecto. В студиях для одноимённых таблиц действует тот же владелец. При изменениях схем карту нужно пересматривать вручную.

[Исключения](../../scripts/boundaries/exceptions.txt) фиксируют 1 632 исходные связи. Столбцы идут в порядке источник, цель, операция, этап удаления, причина. Событие ref учитывает ссылку на модуль отдельно от вызова. Повтор того же вызова из того же модуля не создаёт новую связь.

| Причина | Зачем сохранена связь до переноса |
| --- | --- |
| query, transaction | StaffPhotoController читает через exists? и one, BookingPreviewController через get. SiteReview открывает транзакцию публикации, NewJournalEntry и WaitlistPanel управляют транзакцией и откатом. |
| revision, scope, repo-reference | Восемь потребителей вычисляют версию без SQL. SpaceCalendar задаёт контекст организации. Другие ссылки на OrganizationStorage поддерживают выбор студии. Сама ссылка Repo исчезает с последним обращением. |
| signing, origin, startup | Funnel, OfferQuote, AttendanceCorrection, Waitlist и Workplace используют Endpoint для токенов и конфигурации. Workplace также получает URL. Application управляет запуском и сменой конфигурации. При финальной проверке отделить постоянные обязанности запуска. |
| schema, type-or-module | Существующие выборки и формы знают структуры данных соседей либо передают модуль как значение. Перенос потребует контракта чтения. |
| availability, reverse | Каталог читает доступность расписания. Другие операции требуют вызова фасада против порядка зависимостей до переноса координации. |
| internal, import, worker | Потребитель напрямую использует реализацию, импортирует помощник или ставит работу в очередь. У владельца пока нет заменяющей операции с тем же контрактом. |

## [x] 2.2. Пилот Publication и ревью

Временная копия, Elixir 1.19.5, OTP 28.4.2, MIX_ENV=test. В Athena `70d6d55` компилятор Boundary включён в dev и пропущен в test. AthenaWeb и Mix.Tasks.Athena зависят от Athena, где экспортируются в том числе Repo и Identity.Accounts. В пилоте добавили Boundary 0.11.0 с runtime: false и `[:boundary] ++ Mix.compilers()` также для test. Отдельная верхняя граница Publication без экспортов и зависимостей, Ritmica зависит от Publication, RitmicaWeb от обеих. Вызов `mix compile --force --warnings-as-errors` вернул 1. Из 1 389 предупреждений 141 относится к обращениям во внутренние модули Publication. Пустые экспорты Ritmica отсекают и штатные вызовы. Экспорты для подавления предупреждений не расширяли.

В [предпросмотре](../../lib/ritmica_web/controllers/booking_preview_controller.ex) обход AST через Code.string_to_quoted! и Macro.prewalk нашёл PublishedForm.form_selection/4 на строке 57, ConditionalPaths.booking_branches/3 на 67 и Ritmica.Repo.get/2 на 170. `MIX_ENV=test mix xref trace lib/ritmica_web/controllers/booking_preview_controller.ex` разрешил псевдонимы и подтвердил все три runtime-вызова. Boundary показал нарушения на этих строках. [Трассировщик](../../scripts/boundaries/trace.exs) также видит импорт и ссылки на модули в шаблонах. Динамический apply, построенные имена модулей, сырой SQL и права требуют отдельного ревью и тестов.

## [x] 2.3. Приёмка CI

[Задание boundaries](../../.github/workflows/backend.yml) входит в Backend required. [Команды](../../.agents/architecture.md) проверены в чистой копии после отдельной сборки зависимостей. Первая попытка без deps.compile выявила отсутствие зависимостей на чистом агенте. Локально использована системная libvips 8.18.3 после ошибки загрузки Vix. CI сохраняет прежний режим. mix.exs и mix.lock не менялись.

В отдельной копии внесены реальные вызовы. Проверка завершилась с кодом 1 и показала все четыре нарушения. [Регрессионные тесты](../../test/foundation/boundaries_test.exs) также проверяют неизвестный модуль и удаление устаревшего исключения.

| Изменение | Результат |
| --- | --- |
| OperatorLive → Repo.one/1 при существующем revision/1 | Запрещено |
| Catalog импортирует Scheduling.Scope | Запрещены импорт и вызов public_organization/1 |
| Publication → RitmicaWeb.Endpoint.url/0 | Запрещено |
| Catalog → Publication.base_url/0 при Publication → Catalog.preview_catalog/1 | Запрещено обратное направление |
| OperatorLive → Publication.publish/6 | Разрешено |
| Publication → PublishedForm.catalog/2 | Разрешено внутри области |
| Из BookingPreviewController убран Repo.get/2 | Требуется удалить get/2 и ref |

Формат, строгая компиляция, проверка графа, матрица девяти групп, 9 тестов без ошибок на ritmica_test (boundaries, module_contracts, public_booking_forms), сверка циклов и diff. Локальная проверка Backend required пропустила success и отклонила failure, skipped и cancelled. Удалённый CI и браузер не запускали. Интерфейс и исполнение приложения не менялись.

В отдельной копии исходного дерева измерены две будущие проверки. Сначала разобрать [766 замечаний Credo](02/credo.txt) 1.7.19, `mix credo --all --format oneline` за 4,402 с. Отдельно уточнить состав PLT для Mix и ExUnit и проверить [33 сообщения Dialyzer](02/dialyzer.txt) с Dialyxir 1.4.8, `mix dialyzer --format short`. Расширение PLT зависимостей заняло 116,35 с, повторный запуск с готовой PLT 25,683 с. Замер расширения проходил под параллельной нагрузкой. Обе проверки пока вне обязательного CI.

Откат выполняется возвратом коммитов этапа в обратном порядке. При ложном срабатывании исправить правило с тестом. Далее 3.1 — проверить путь образа до публикации.
