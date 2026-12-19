# 7. Декомпозиция и миграции

Исходный срез 8b86a8c с локальными изменениями codex/visual после [этапа 6](06-report.md). Сверены [контракты](../archive/decomposition/code-decomposition-contracts.md). До переноса на ritmica_test, --max-cases 1 --seed 7070 прошли 62/62 из journal_live, groups_workplace, schedule_creation_editor, shared_catalog, publication_workplace, master_pro_workplace, organization_migrator и scheduling/journal_windows.

## До переноса

| Задача | Вход → состояние → операция → обновление |
|---|---|
|7.1|patch журнала → WorkplaceLive разбирает фильтры, читает Journal и пространства, загружает Visit и подписывается → смена URL или сообщение обновляет строки|
|7.2|Выбор в JournalWindows → Windows.preview и apply считают пересечения в Windows → Command под ключом повторяет расчёт с блокировкой → запись и аудит. Перетаскивание → JournalMove хранит предложение → Bookings.staff_reschedule → уведомление и перечитывание|
|7.3|ScheduleEditor → строки и исключения → локальное время и проверка правил → создание клиентов и Groups.create/edit → возврат к расписанию|
|7.4|SessionCard получает details → выбор клиента, Bookings.book либо отметка Visit и AttendanceSheet → refresh и представление статусов|
|7.5|CatalogSection загружает данные и сохраняет услугу с назначениями → BranchScope разбирает locations через AdminFields, проверяет выбор и строит видимость → обновление справочника|
|7.6|PublicationLive получает роль и форму → load, values, content, токен EditorPreview, сохранение по ревизии → отдельная публикация → публичная версия|
|7.7|WorkplaceSidebar по контексту собирает маршруты, права, панель и текущий пункт → звезда BranchPanelLive. SidebarStaff ведёт график сотрудников → подтверждение плана → обновление|
|7.8|Ручная Ecto-миграция → public, функция студии и триггер создания → OrganizationMigrator сверяет историю 1–21 и обновляет маршруты по студиям|

## После переноса и проверки по задачам

Пути тестов ниже относительно [test](../../test), названия без суффикса `_test.exs`. Каждый пункт сопоставляется с одноимённой строкой исходной карты. Для всех семи сценариев сохранены маршруты, имена событий, ключи и разметка. Удалённые реализации не имеют оставшихся вызывающих мест. Ниже указаны действующие точки входа и исключения.

### 7.1. Журнал и календарь

[WorkplaceLive](../../lib/ritmica_web/live/journal/workplace_live.ex) обрабатывает patch и подписку. [JournalFilters](../../lib/ritmica_web/live/journal/journal_filters.ex) нормализует день, сотрудников, статус, масштаб и цвет и строит контекст возврата. [JournalDay](../../lib/ritmica_web/live/journal/journal_day.ex) загружает филиал в контексте выбранного дня, строки, пространства, резервы, окна и группы. Карточка отдельно читает Visit и историю по вкладке. Пять входов в редакторы календаря объединены в open_calendar_editor. JournalPaths и ScheduleDrawer остаются общими владельцами адресов. SpaceCalendar использует Repo.with_organization внутри проверки доступа к филиалу.

[scheduling/journal_live](../../test/scheduling/journal_live_test.exs) проверяет переключение филиала, комментарий из другой вкладки, сохранение даты и повтор. [module_contracts](../../test/foundation/module_contracts_test.exs) сравнивает обе ссылки с исходными датой, сотрудниками, пространствами, цветом, услугой, статусом и масштабом. Проверка закрытия с клавиатуры ниже.

### 7.2. Окна и перенос

JournalWindows хранит выбранные интервалы. Windows.preview и apply используют один [WindowConflicts](../../lib/ritmica/scheduling/window_conflicts.ex). Повторный расчёт под блокировкой внутри Command предшествует записи и аудиту. JournalMove проверяет сессию и ключ, хранит только предложение [MoveProposal](../../lib/ritmica_web/live/journal/move_proposal.ex). [ConfirmMove](../../lib/ritmica/scheduling/confirm_move.ex) выбирает Groups.change_session, BookingEditor.update или staff_reschedule. Reschedule внутри команды блокирует ресурсы и переносит оплату и покрытия. После успеха компонент обновляет родителя и для визита сообщает подписчикам. Отмена очищает предложение. WorkScheduleLive редактирует график и сохраняет собственные фильтры, предложения переноса не дублирует.

Проверены scheduling/journal_windows, booking_editor, concurrency (гонка переноса и закрытия пространства на разных соединениях), foundation/work_schedule и journal_live (отмена и устаревшая ревизия).

### 7.3. Серии

[ScheduleDraft](../../lib/ritmica_web/live/groups/schedule_draft.ex) обновляет строки и день. [Recurrence](../../lib/ritmica_web/live/groups/recurrence.ex) разворачивает даты с исключениями и проверяет локальное время, прошедшие даты, тренеров и вместимость. [ScheduleReview](../../lib/ritmica_web/live/groups/schedule_review.ex) ведёт исключение и возврат конфликтных дат, вызывает Groups.preview_spaces. ScheduleEditor перечитывает доступный каталог перед отправкой. [ScheduleSubmission](../../lib/ritmica_web/live/groups/schedule_submission.ex) разрешает выбор клиента, Groups.with_new_customers объединяет создание клиентов и серии в транзакцию. После успеха родитель получает дату первой сессии. Финальные ограничения остаются в Scheduling.Groups. Проверены foundation/schedule_creation_editor, pro_group_schedule, pro_personal_schedule и groups_workplace, включая перенос комнаты, конфликт одной даты, копию, повторения и откат создания клиента.

### 7.4. Участники

Groups.session → [Journal.session_participants](../../lib/ritmica/scheduling/journal.ex) со scoped_bookings, выборкой видимых клиентов и групповым чтением оплат. SessionCard хранит выбор и модальные состояния. [ParticipantBooking](../../lib/ritmica_web/live/groups/participant_booking.ex) проверяет доступность и выполняет запись выбранного клиента в in_groups. [RollCall](../../lib/ritmica_web/live/groups/roll_call.ex) вызывает Visit и AttendanceSheet, обрабатывает результат с refresh. ParticipantStatus используется также JournalBooking. История осталась в общей History. Отмена участия и создание клиента с записью остались отдельными командами карточки. Изменений публикации доменных событий нет.

Проверены группы, повтор победителя гонки за последнее место, отмена, ведомость и возврат из карточки клиента. [architecture_performance](../../test/workplace/architecture_performance_test.exs) сравнивает частоты запросов по таблицам для одного и нескольких участников и отсутствие чтения аудита при открытии. Обычный режим с фикстурой 100, без повторения длительных замеров этапа 1.

### 7.5. Каталог

[CatalogRead](../../lib/ritmica_web/live/studio/catalog_read.ex) читает сеть и филиал для StudioLive. CatalogForm разбирает одиночный и множественный locations, отбрасывает пустую строку, сохраняет недопустимое значение как nil для отказа при проверке. BranchScope оставляет visible и targets. В lib/ritmica нет AdminFields. [ServiceChange](../../lib/ritmica/catalog/service_change.ex) сохраняет категорию, услугу, назначения, условия сотрудников и предоплату в существующем порядке. Веб-слой передаёт выбранные филиалы и преобразует результат проверки назначения. Проверены module_contracts, foundation/shared_catalog, workspace_catalog, architecture_performance и группа catalog.

Прямые чтения организаций и назначения сотрудника перенесены в Publication и Identity. Repo.revision вычисляет ревизию без чтения. Существующие обёртки транзакций в NewJournalEntry, WaitlistPanel и SiteReview оставлены для атомарности составных операций. Endpoint не менялся в запуске, URL, доказательствах Workplace, HMAC Waitlist, AttendanceCorrection, OfferQuote и Funnel. Сохранены соли, ключи, сроки и форматы.

### 7.6. Публикация

[PublicationRead](../../lib/ritmica_web/live/publication/publication_read.ex) читает доступные формы и ссылки. Publication.editor_organization проверяет publication, review_organization для SiteLive проверяет manage. [BookingDraft](../../lib/ritmica_web/live/publication/booking_draft.ex) собирает содержимое формы, AppearanceEditor ведёт кадрирование и оформление, DraftPreview выдаёт приватный токен. PublicationLive координирует загрузки файлов, сохранение ревизии и передачу на проверку. Publication выпускает проверенную версию. PublicBooking продолжает читать опубликованные условия. Проверены foundation/publication_workplace, channels/public_booking_forms, legacy_booking_transition и classic_booking, включая старую ссылку, приватность, устаревшую ревизию, доступ администратора, повтор подтверждения и единственный учёт конверсии.

### 7.7. Команда и меню

[SidebarSections](../../lib/ritmica_web/components/sidebar_sections.ex) строит доступные разделы из существующих политик. ActiveSection определяет маршрут. WorkplaceSidebar отображает меню, BranchPanelLive изменяет избранное, BranchPanelUI сопоставляет его с доступными ссылками. SidebarStaff отвечает за график. PlanPreview вычисляет даты и последствия изменения. Identity.check_membership_revision проверяет актуальность привязки для StaffEditor. Авторизация назначений остаётся в Identity. Проверены foundation/branch_panel, admin_access_matrix, organization_permissions, staff_personnel_live, work_schedule, master_pro_workplace, pro_personal_schedule и channels/master_pro_acceptance. Проверки включают изоляцию одинаковых ID, отзыв, скрытые разделы и независимые настройки филиалов.

### 7.8. Миграции

[Генератор](../../lib/mix/tasks/ritmica.gen.studio.ex) запускается командой `mix ritmica.gen.studio 22 add_example`. Флаг `--studio-only` исключает public. Команда не запускает Repo. В каталоге миграций блокировка на время генерации, эксклюзивное создание нового файла и проверка последовательности. [OrganizationVersions](../../lib/ritmica/organization_versions.ex) читает объявления функций по порядку файлов при сборке. OrganizationMigrator пересобирается при смене списка или содержимого. Версия 1 базовая, далее требуется строка CREATE FUNCTION platform.apply_studio_vN(. Формат сверён с 19–21. Текущая цель 21. Реальная версия 22 не выпускалась.

[organization_generator](../../test/foundation/organization_generator_test.exs) копирует историю во временный каталог, сверяет старые файлы, пропуск и дубликат, генерирует тестовый ALTER. На одноразовой БД с нуля создаёт две студии, обновляет public, повторяет Ecto, имитирует конфликт колонки в первой, проверяет историю и чтение второй. Пока повтор первой не закоммичен, отдельное соединение создаёт новую студию с полной историей и версией маршрута. [organization_migrator](../../test/foundation/organization_migrator_test.exs) проверяет реальный выпуск с v2, частичный отказ v5, исправление маршрута, создание при остановленном пакете и повтор. Исторические файлы не редактировались.

**Выпуск и восстановление.** Заменить NULL в заготовке до выпуска, проверить экранирование схемы через %I и совместимость старого чтения с обеими схемами. Подготовить и проверить восстановление согласованной копии public, platform и студий. Сначала выпустить совместимое чтение и добавочные изменения, собрать с новым файлом, выполнить Ritmica.Release.migrate, проверить Ritmica.Release.studio_migrations, версии новых студий и ready. При частичном отказе остановить переключение чтения, исправить причину из реестра ошибок и повторить migrate. Не переписывать файл и не исправлять историю вручную. Удаление старых полей вынести в следующий выпуск после сверки данных. Для необратимой ошибки остановить запись, восстановить согласованную копию отдельно, сверить кассу, историю и изменения после копии до переключения. Реальное восстановление базы в этом этапе не проводилось.

## Протокол

- PostgreSQL 127.0.0.1:32769, MIX_ENV=test, POSTGRES_DB=ritmica_test. Наборы последовательно через `mix test --max-cases 1`. Одноразовые БД двух тестов миграций удаляются после завершения. Начальный набор с seed 7070 повторён после выделения модулей, 62/62.
- 7071 прошли 4/4 новых проверок. При расширении теста генератора 7072 сначала отказал с check_violation. В фикстуре исправлено создание организации, резервирование постоянного адреса и вызов provision_studio в одной транзакции. Повтор 2/2. Ограничение БД сохранено.
- Полный 7073 прошёл 578/578 за 247,5 с. В журнале предупреждения фоновой очистки при заблокированных и неподдерживаемых схемах. После старта этого прогона объединены переходы календаря, выделен ScheduleReview, перенесены транзакция создания клиентов и чтение SiteLive, добавлен тест оплаченного переноса.
- Финальный 7074 прошёл 83/83 за 63 с. В foundation проверены journal_live, groups_workplace, schedule_creation_editor, pro_group_schedule, pro_personal_schedule, publication_workplace, organization_generator, module_contracts и architecture_performance. В payments_test строка 75 выбрала тест предоплаты. Отдельно выполнен 7075 для [оплаченного переноса](../../test/payments/payments_test.exs#L733). Первый запуск обнаружил неверное ожидание внутреннего id в публичном результате charge. После сравнения ID из распределений и суммы из результата прошёл 1/1. При занятом слоте визит и распределение неизменны, повтор возвращает тот же новый ID, кассовая проводка одна.
- `mix format --check-formatted`, `mix compile --warnings-as-errors` для dev и test, `mix help ritmica.gen.studio`, `elixir scripts/test_groups.exs matrix` (6 групп), `node --check development/architecture/performance/modules-browser.cjs`, `git diff --check`. Context7 не ответил при разрешении библиотеки, сигнатура run/4 проверена по документации установленного ecto_sql 3.15.0.
- Один экземпляр обновлён через `./scripts/demo.sh`, ritmica_demo на 4000. Yaak без выбранного окружения, временный GET [ready](http://127.0.0.1:4000/health/ready) вернул 200. [Chrome и маршруты](screens.md) · [результаты](performance/modules-browser.json). Вначале сценарий обращался к скрытой ссылке таблицы, исправлен на видимое событие календаря. Прошли 14 сочетаний роли, размера и темы, 68 открытий без переполнения. Разметка и CSS не менялись. Отдельного сравнения пикселей и повторного обхода всех ошибок форм нет, на этом срезе ошибки проверены тестами.
- 7076 прошли 79/79 за 43,5 с. Весь payments/payments, foundation/branch_panel, organization_permissions, admin_access_matrix, workspace_catalog, work_schedule, staff_personnel_live, organization_migrator и channels/master_pro_acceptance, public_booking_forms, legacy_booking_transition. Полный комплект после уточнений не повторялся. Контейнер, публикация и релиз в живую среду не выполнялись.

## Итог и возврат

Приняты отдельно [7.1](tasks/7.1.md), [7.2](tasks/7.2.md), [7.3](tasks/7.3.md), [7.4](tasks/7.4.md), [7.5](tasks/7.5.md), [7.6](tasks/7.6.md), [7.7](tasks/7.7.md), [7.8](tasks/7.8.md). Коммитов нет. Для возврата отдельного сценария перенести функции из указанных модулей в прежнего владельца, вернуть вызовы и импорты из строки исходной карты и повторить соответствующие тесты. Для 7.8 до выпуска следующей миграции вернуть фиксированный диапазон 1–21 и убрать задачу генератора и OrganizationVersions. Не сбрасывать дерево к HEAD, там нет части предыдущих работ.

Далее [8.1](tasks/8.1.md). Сохранить семантику фильтров и ссылок, ключи и ревизии, один источник состояния диалога, предварительную и финальную проверки, возврат фокуса на видимое событие календаря. Эталонные снимки этапа 1 не перезаписывались.
