# Модули Ritmica

[Правила сопровождения связей](../../.agents/architecture.md#relix) · [Инвентаризация вызовов](../../development/reports/relations/calls.tsv) · [Таблицы](../../development/reports/relations/tables.tsv)

У Access есть также реестр Audit, у Organizations — Spaces, у Growth — CRM и Campaigns, у Visits — Network. Web собирает экраны через фасады, Core проверяет одноразовые проекции и курсоры. Bootstrap и Mix отвечают за запуск и инструменты. Владелец данных сохраняет авторизацию и транзакцию. Для чтения команды и списка членств Identity использует `Access.read_team/3` с правом manage и запретом записи через Repo.

[Справочники и граф связей Relix](relations/README.md) · [ТЗ 0.2.0](../specs/relix-020.md) · [Проверки и измерения](../../development/reports/relations/relix-020.md)

### Проверка уже загруженных связей

Владелец получает строки после актуальной авторизации в маршруте компании. [RelationRead](../../lib/ritmica/relation_read.ex) объявляет Preloaded для скаляров и полных списков с позицией, а также для явно названных владельцем нативных порядков. Разрешение действует один раз в текущем процессе, привязано к нормализованному запросу и источнику. Доступ извне через обычное чтение закрыт для частных проекций. Успешная проверка формы строк не доказывает полноту SQL. Сверяйте независимые факты в ContractTest.

Для полной последовательности передавайте материализованный список и функцию проекции одной строки. Проверка охватывает исходную длину, уникальность и порядок, включая последнюю строку. Наблюдатель получает одно событие sequence с общим числом строк. Для сортировки средствами PostgreSQL и скрытых полей сохранена проверка страниц. Выборку из одной страницы нельзя принимать за полное множество.

[Окна журнала](../../lib/ritmica/scheduling/windows.ex) проверяют общую локацию исполнителей через [ScheduleStaff](../../lib/ritmica/catalog/schedule_staff.ex) в текущей транзакции. Для Search разрешены только заранее проверенные исполнители и одна уже доступная локация. После смены версии вопроса продолжение со старым курсором требует повторного открытия первой страницы.

Ritmica — приложение Elixir/Phoenix. При изменении бизнес-правила начните с публичного контекста в `lib/ritmica/`. HTTP-маршруты и контроллеры находятся в [RitmicaWeb](../../lib/ritmica_web/router.ex).

## Сквозные операции расписания

Начните с [карты входов и обязанностей всех модулей](schedule-reads.md). Для сайта Master и Pro основной сценарий — [дата, услуга и необязательный исполнитель](../specs/schedule-reads-spec.md#contracts). При изменении любого источника проверьте [влияние на журнал, предложения и запись](../engineering/schedule-checks.md#change-review). Стадию реализации сверяйте по [очереди](../../development/schedule-reads/README.md).

Для новых межмодульных операций см. [требования к контрактам и ревью](../specs/schedule-reads-spec.md#maintenance). Текущий состав экспортов определяет реестр.

## Как проверить зависимость

В [реестре](../../scripts/boundaries/modules.txt) найдите модуль, его владельца, таблицу и экспортируемые операции. [Направления вызовов](../../scripts/boundaries/owners.txt) образуют упорядоченный граф. [Политика](../../scripts/boundaries/policy.exs) дополнительно ограничивает получателей. Реестр Ecto включает проекции. За каждую физическую таблицу отвечает один владелец, которого Foundation сверяет с БД. [Проверки CI](../engineering/ci.md) запрещают временные исключения и циклы файлов.

| Сценарий | Кто принимает решение |
| --- | --- |
| Запуск | Bootstrap устанавливает ограничения libvips. Publication.Runtime перечисляет процессы публикации, RitmicaWeb.Runtime подключает Endpoint и обновляет конфигурацию. |
| Доступ и вход | Access применяет права на локации и проверяет опубликованную форму через [Forms](../../lib/ritmica/access/forms.ex). Identity создаёт сессию. Public выбирает предложение. |
| Создание компании | Organizations владеет локациями и адресами. Setup управляет шагами мастера и [настройками](../../lib/ritmica/organizations/settings.ex) под блокировкой компании. |
| Услуги и клиенты | Catalog сохраняет услугу через ServiceChange. Money координирует предоплату через ServiceCheckout. Customers проверяет доступ к клиенту и рассчитывает цену. |
| Запись и расчёты | Visits создаёт запись через BookingCreation. VisitData предоставляет факты посещений. Money фиксирует доли платежа и освобождает резерв через Allocation. |
| Публикация | EditorScope проверяет права и активную форму. MediaPrune повторно проверяет ссылки на медиа под блокировкой перед удалением. |
| Аналитика и уведомления | Growth задаёт аудитории и отчёты по конверсиям. Delivery проверяет согласие и выполняет доставку. Reports получает ограниченные выборки. |
| Эксплуатация | Operations отвечает за миграции и готовность. Core предоставляет хранилище и общие примитивы. Web вызывает разрешённые операции контекстов. |

## Точки входа

В [отчётах](../../lib/ritmica/reports/) Summary отвечает за сводные показатели, CardRows за группировку строк, Timeline за курсоры, DailyFacts за значения одного дня. Направление вызовов идёт от отчёта к выборкам расписания. [NavigationProof](../../lib/ritmica_web/components/navigation_proof.ex) хранит правила подписи и срок действия переходов отдельно от роутера.

[Настройки отчётов](../../lib/ritmica/reports/) разделены между LayoutOptions и CardSelection. CashFacts, AllocationFacts и PassLedger предоставляют выборки платежей для отдельных отчётов. Допустимые операции и получатели перечислены в [политике границ](../../scripts/boundaries/policy.exs). [StaffDescription](../../lib/ritmica_web/components/staff_description.ex) преобразует описание в безопасный HTML при выдаче. Проверка готовности находится в [Operations.Readiness](../../lib/ritmica/operations/readiness.ex).

В [публикации](../../lib/ritmica/publication/) IndividualSettings и BookingOptions проверяют параметры, FormOrigin проверяет источник встраивания, Appearance задаёт кадры и лимиты. Данные для выдачи по предложениям формы готовит [PublicOffers](../../lib/ritmica/catalog/public_offers.ex). [Customers](../../lib/ritmica/customers.ex) проверяет контакты подбора. Общие правила номера находятся в [Phone](../../lib/ritmica/phone.ex). [Tokens](../../lib/ritmica/tokens.ex) выдаёт случайные токены, [SecretDigest](../../lib/ritmica/secret_digest.ex) вычисляет HMAC, [SealedPayload](../../lib/ritmica/sealed_payload.ex) шифрует и открывает данные с привязкой к назначению.

| Область | Модули и ответственность |
| --- | --- |
| Аккаунты и права | [Identity](../../lib/ritmica/identity.ex) — аккаунты и роли. [Access](../../lib/ritmica/access.ex) — проверка полномочий и области доступа. [Audit](../../lib/ritmica/audit.ex) — журнал действий. |
| Хранение, повторы и подпись | [OrganizationStorage](../../lib/ritmica/organization_storage.ex) выбирает маршрут. [Command](../../lib/ritmica/command.ex) захватывает ключ в транзакции вызывающей стороны. [Revision](../../lib/ritmica/revision.ex) вычисляет ревизию, [Signing](../../lib/ritmica/signing.ex) подписывает данные. [Контракты](../../development/modularity/07-report.md). |
| Компании и локации | [Organizations](../../lib/ritmica/organizations.ex) направляет создание компании в Creation, реестр оператора в Registry, настройку локации в [BranchSetup](../../lib/ritmica/organizations/branch_setup.ex). [Spaces](../../lib/ritmica/spaces.ex) проверяет вместимость пространств, [SiteAddresses](../../lib/ritmica/site_addresses.ex) ведёт адреса, [Blocks](../../lib/ritmica/blocks.ex) проверяет доступность функциональных блоков. |
| Каталог и исполнители | [Catalog](../../lib/ritmica/catalog.ex) выдаёт условия услуги и видимых исполнителей. Назначения принадлежат Assignments, настройки локации в каталоге — BranchSettings. [Направления вызовов и контрольные выборки](../../development/modularity/08-report.md). |
| Расписание и визиты | [Scheduling](../../lib/ritmica/scheduling.ex) — графики, групповые занятия и доступность. [Bookings](../../lib/ritmica/bookings.ex) — создание и переходы состояний записей. [ShiftCancellations](../../lib/ritmica/shift_cancellations.ex) — массовая отмена рабочего дня сотрудника. |
| Публичная запись | [Publication](../../lib/ritmica/publication.ex) — версии форм и шаблонов. [PublicBooking](../../lib/ritmica/public_booking.ex) — запись из опубликованной формы через общий механизм бронирования. [ClientLogin](../../lib/ritmica/client_login.ex) — попытки входа и подтверждение контакта в публичной форме. |
| Клиенты и коммуникации | [Customers](../../lib/ritmica/customers.ex) — карточки клиентов организации и их привязка к аккаунтам. [Notes](../../lib/ritmica/notes.ex) — заметки с правами объекта. [Notifications](../../lib/ritmica/notifications.ex) — намерения доставки и повторы. [Waitlist](../../lib/ritmica/waitlist.ex) — лист ожидания и приглашения на свободные слоты. |
| Календари и публикация слотов | [CalendarFeed](../../lib/ritmica/calendar_feed.ex) — персональная отзываемая iCalendar-лента сотрудника. [SlotPost](../../lib/ritmica/slot_post.ex) — SVG и текст для публикации выбранных свободных слотов. |
| Оплата и остатки | [Payments](../../lib/ritmica/payments.ex) — настройки продавца, оплата, распределение сумм и кассовый журнал. Возвраты, перенос, фискализация и настройки доступны через Payments. Сохранение услуги с предоплатой координирует [ServiceCheckout](../../lib/ritmica/service_checkout.ex). [Passes](../../lib/ritmica/passes.ex) и [Certificates](../../lib/ritmica/certificates.ex) — абонементы, сертификаты и их остатки. |
| CRM и продвижение | [CRM](../../lib/ritmica/crm.ex) — классификация клиентов, сегменты и лояльность. [Campaigns](../../lib/ritmica/campaigns.ex) — аудитории рассылок и состояние доставки. [Analytics](../../lib/ritmica/analytics.ex) — атрибуция, конверсии Метрики и расходы Директа. |
| Отчётность и эксплуатация | [Reports](../../lib/ritmica/reports.ex) — визиты, выручка и загрузка. [Payroll](../../lib/ritmica/payroll.ex) — расчётные записи о вознаграждении. [DataExchange](../../lib/ritmica/data_exchange.ex) — импорт и выгрузка XLSX. [Operations](../../lib/ritmica/operations.ex) — диагностика релиза. |

Публичная форма и рабочий журнал используют общий механизм записи. Правила визита ищите в `Bookings`, доступность времени и мест — в `Scheduling`, а денежные операции — в `Payments`. Внешние протоколы и шаги проверки описаны в [справочнике интеграций](../integrations/README.md).

[Переходы визита, расчёта и доставки](../../development/modularity/09-report.md) описывают порядок блокировок и повторов. Внутренние шаги BookingAllocation, BookingScope и BookingTransition вызываются только внутри Visits. Платёжные команды получают снимки через [VisitFacts](../../lib/ritmica/visit_facts.ex), журнал читает пакетные данные через Payments. Внешние потребители используют фасады Bookings, Scheduling, ShiftCancellations, Payments и Notifications.

В журнале [Publication.Journal](../../lib/ritmica/publication/journal.ex) выбирает опубликованные формы и пары услуги с исполнителем. [PublicSessions](../../lib/ritmica/scheduling/public_sessions.ex) передаёт выборку в [Windows](../../lib/ritmica/scheduling/windows.ex). Она выполняется внутри проверенного контекста компании после допуска к журналу и публичной записи. [WindowAccess](../../lib/ritmica/window_access.ex) проверяет права на окна, [WorkdayView](../../lib/ritmica/scheduling/workday_view.ex) строит ячейки и данные редактора, [SeriesPlan](../../lib/ritmica/scheduling/series_plan.ex) вычисляет повторы. Часы локации и ссылки на карту обрабатывает [LocationDetails](../../lib/ritmica/organizations/location_details.ex).

Для отчётов [ReportFacts](../../lib/ritmica/scheduling/report_facts.ex) ограничивает выборки по локации и периоду, [AttendanceFacts](../../lib/ritmica/scheduling/attendance_facts.ex) собирает показатели посещений, отмен и групп. Ночные задачи проверяют выбранную компанию. Границы календарных дней вычисляет [LocalTime](../../lib/ritmica/local_time.ex). Декодирование и создание вариантов фотографий для каталога и форм выполняет [ImageVariants](../../lib/ritmica/media/image_variants.ex).


[Карта пяти экранов и бюджеты SQL](../../development/modularity/11-report.md) связывает маршруты кабинета с модулями чтения. Для сегментов используйте CRM, для запуска и повтора рассылки — Campaigns. Согласие и привязку контакта проверяет Customers. [Расчёт по кампаниям](../../lib/ritmica/analytics/campaign_report.ex) вызывается через Analytics.report/5 после проверки доступа. Данные визитов предоставляет VisitFacts, суммы платежей и возвратов группирует [Payments.Revenue](../../lib/ritmica/payments/revenue.ex).

## Роли и область доступа

| Роль | Где действует | Что разрешено | Запись в PostgreSQL |
| --- | --- | --- | --- |
| Администратор платформы | `/admin`, вход через `/admin/sign-in` | Управление компаниями, подключёнными модулями и служебными операциями | `accounts.operator = true` |
| Владелец | `/panel`, вход через `/panel/sign-in` | Все локации компании, управление сотрудниками и их правами | Действующая запись `memberships.role = 'owner'` с соответствующим `organization_id` |
| Администратор | `/panel`, назначенные локации | Действия, разрешённые настройками роли и назначениями | `memberships.role = 'admin'`. Профиль записи (`reception`) ограничен своими настройками прав |
| Исполнитель | `/panel`, собственные записи и занятия | Действия в пределах активной карточки исполнителя и назначенных локаций | `memberships.role = 'performer'` |

Область доступа задаётся на уровне роли. «Только свои» ограничивает журнал, занятия, изменение графика, календарь и статистику активной карточкой сотрудника в назначенных ему локациях. Учётная запись и карточка связываются в рамках компании. Без действующей привязки рабочие данные недоступны. У системной роли «Исполнитель» и её производных всегда действует эта граница. Для остальных рабочих ролей старые настройки без `data_scope` означают доступ в назначенных локациях. В `organizations.role_policies` поле `data_scope` принимает `own` или `branches`, у пользовательских ролей оно хранится в `permissions`.

Служебные полномочия назначаются на уровне платформы. Владелец управляет рабочими ролями внутри своей компании. Существующие пользовательские роли сохраняют название, основу и область прав.

## Кабинет после девяти этапов архитектуры

| Прежний механизм и потребители | Текущий владелец и граница |
|---|---|
| Полная перезагрузка списка при смене вкладки клиента, повторный поиск абонементов | [OperationsLive](../../lib/ritmica_web/live/operations/operations_live.ex) сохраняет страницу при совпадении контекста. [FinanceLive](../../lib/ritmica_web/live/finance/finance_live.ex) разделяет подсказки, реестр, карточку и историю. [Карта чтения и блокировок](../../development/architecture/01-report.md) перечисляет оставшиеся managed для команд. |
| Локальная обработка растущих реестров | [Карта по разделам](../../development/architecture/02-report.md) перечисляет серверные запросы и оставшиеся TableCollection. Календарь, состав занятия и сводные группы нужны целиком для действий и расчётов. При переносе их надо отделить от расчётного набора. |
| Отдельные ссылки клиента, визита и расписания | [TableLinks](../../lib/ritmica_web/components/table_links.ex), [EntityTrail](../../lib/ritmica_web/components/entity_trail.ex) и VisitSheet. [Старые ссылки](../../development/architecture/03-report.md) поддерживаются для сохранённых адресов. Права объекта проверяет принимающий контекст. |
| Локальные подтверждения выхода и проверки сессии | [Защита форм](../../priv/static/workplace/editors.js) координирует выход. [WorkplaceAuth](../../lib/ritmica_web/workplace_auth.ex) проверяет сессию. События LiveComponent проверяют доступ отдельно. [Редакторы](../../development/architecture/04-report.md) и [матрица прав](../../development/architecture/05-report.md) описывают границы адаптеров. |
| Разрозненные форматы, журналы и вкладки | [Values](../../lib/ritmica_web/values.ex), [History](../../lib/ritmica_web/components/history.ex), DetailPanel и FilterBar. [Источники](../../development/architecture/06-report.md) сохраняют порядок и предметные права. [Сценарии экранов](../../development/architecture/08-report.md) включают специализированную сетку времени и внешнюю форму. |
| Смешанные обработчики расписания, каталога, публикации и меню | [Карта до и после](../../development/architecture/07-report.md) связывает JournalFilters, WindowConflicts, ScheduleDraft, Recurrence, Journal.session_participants, CatalogRead, PublicationRead и SidebarSections с тестами, командами и оставшимися владельцами состояния. |
| Вручную заданный диапазон версий | [OrganizationVersions](../../lib/ritmica/organization_versions.ex) читает историю при сборке. [OrganizationMigrator](../../lib/ritmica/organization_migrator.ex) сверяет каждую студию. Следующий файл создаёт [генератор](../../lib/mix/tasks/ritmica.gen.studio.ex). [Обновление и восстановление](../../development/architecture/09-report.md). |

## Проверка владельца

[Реестр модулей](../../scripts/boundaries/modules.txt) задаёт область, модуль, источник Ecto и разрешённые внешние операции. Прочерк означает отсутствие источника или экспорта. [Владелец таблицы](../../development/modularity/02/tables.txt) отвечает за запись. Указание источника у читающей проекции не даёт ей права менять таблицу. Например, BookingReservations в [ReservationFacts](../../lib/ritmica/reservation_facts.ex) читает данные визитов для проверки изменений локации. [Направления](../../scripts/boundaries/owners.txt) и ограничения отдельных вызовов в [политике](../../scripts/boundaries/policy.exs) применяются вместе.

OrganizationStorage разрешает маршрут под блокировкой. [Context](../../lib/ritmica/organization_context.ex) вычисляет префикс без запросов, [StudioHistory](../../lib/ritmica/studio_history.ex) хранит поддерживаемые версии. OrganizationJobs заново выбирает маршрут для фоновой работы. OrganizationCleanup обрабатывает ошибки по организациям. За обновление отвечает Release через OrganizationMigrator. [Репетиция и возврат](../engineering/ci.md#репетиция-возврата).
