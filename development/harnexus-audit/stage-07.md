# 07 · Архитектура и границы ответственности

14 декабря 2026, Москва (UTC+3) · **T01 проверен с отклонениями.** Три цепочки из трёх, одна строка покрытия, блокировок нет. В [реестре](findings.md#hn-07-01--обязательная-предоплата-пропускается-при-выборе-только-на-месте) три подтверждённые проблемы и два предложения. [Схемы изменений](evidence/07/architecture.html) и [три воспроизводимые проверки](evidence/07/probes.md).

**Сначала исправить HN-07-01.** В тестовой студии с активным магазином владелец назначил услуге обязательную предоплату, сохранив «На месте» единственным способом оплаты. Гостевой POST подтвердил визит на 1 500 ₽ без резерва и попытки оплаты. В контроле с «Онлайн» он вернул pending. Этот пример получен в SQL Sandbox. Визит 1 демо оплачен на месте и к дефекту отношения не имеет.

## Матрица T01

Строки построены по [ответственности контекстов](../../docs/specs/backend-spec.md#L19). Показаны публичные функции, через которые проходят эти три сценария, и ближайшие потребители. Номер у теста ведёт к проверке. Знаком † отмечено чтение кода или результат предыдущего этапа без нового прогона этого теста.

| Контекст | Публичный вход и вызывающий модуль | За что отвечает | Проверка |
|---|---|---|---|
| Организация и доступ | [Access.run/4, run_locked/5](../../lib/ritmica/access.ex#L9) из Windows, Bookings и Payments.Transaction. [OrganizationStorage.run/2](../../lib/ritmica/organization_storage.ex#L97) из Scheduling и Bookings | Маршрут данных организации, членство, блокировки. В публичной записи дополнительно [Scope.allow_public/1](../../lib/ritmica/scheduling/scope.ex#L20) | [Одинаковые ID](../../test/foundation/organization_storage_test.exs#L179) |
| Публикация и вход формы | FormController и PublicBookingController → [PublicBooking.availability/2](../../lib/ritmica/public_booking.ex#L71), [book/5](../../lib/ritmica/public_booking.ex#L314) → [PublishedForm.with_version/2](../../lib/ritmica/publication/published_form.ex#L153) | Версия, доступные филиалы, условия формы, контакт и согласия | [HTTP гостя](../../test/channels/channels_test.exs#L363), [контроль дня](evidence/07/probes.md#L92) |
| Каталог и политика услуги | CatalogSection → [Catalog.update_service/5](../../lib/ritmica/catalog.ex#L499). Scheduling, BookingWeek и BookingAllocation → [Service.apply_policy/3](../../lib/ritmica/catalog/service.ex#L188), [Offers.for_service/5](../../lib/ritmica/scheduling/offers.ex#L9) | Предложения, цена, шаг, длительность и буферы. Регистрация политики предоплаты отдельно через Payments.Settings | [Снимок условий](../../test/scheduling/bookings_test.exs#L10), HN-07-01 |
| Расписание и журнал | PublicBooking → [Scheduling.public_availability/6](../../lib/ritmica/scheduling.ex#L368). WorkplaceLive → [Windows.slots/7](../../lib/ritmica/scheduling/windows.ex#L669) и [Journal.free_windows/6](../../lib/ritmica/scheduling/journal.ex#L77) | Допустимые старты, фоновая сетка и интервалы занятости | [Четыре чтения](../../test/scheduling/master_pro_test.exs#L58), [точное окно в двух схемах](../../test/scheduling/journal_windows_test.exs#L9) |
| Команды визита и клиенты | NewJournalEntry → [BookingEditor.create/5](../../lib/ritmica/scheduling/booking_editor.ex#L77) → [Bookings.book/5](../../lib/ritmica/bookings.ex#L45). PublicBooking → [book_published_guest/4 или public_for_account/6](../../lib/ritmica/bookings.ex#L117). Bookings → [Customers.store_public_consents/2](../../lib/ritmica/customers.ex#L313) | Привязка клиента, идемпотентность, актуальность условий, занятие интервала | [Редактор и публичная выдача](../../test/scheduling/booking_editor_test.exs#L16), [перенос](../../test/scheduling/bookings_test.exs#L109) |
| Платежи | VisitFinance → [Payments.charge/6](../../lib/ritmica/payments.ex#L170). BookingAllocation → [hold/2](../../lib/ritmica/payments.ex#L40). Worker → [settle/2](../../lib/ritmica/payments.ex#L309) | Попытка, доли, проводка, чек, решение по резерву | [Платёж](../../test/payments/payments_test.exs#L280), [срок](../../test/payments/payments_test.exs#L352), [касса](../../test/payments/payments_test.exs#L532) |
| Абонементы и сертификаты | BookingAllocation → [Passes.reserve/2](../../lib/ritmica/passes.ex#L185). Payments, Queries и Journal → [Certificates.credit/2](../../lib/ritmica/certificates.ex#L195) | Покрытие визита и остаток к оплате | [Частичный зачёт](../../test/payments/payments_test.exs#L847), [фильтр](../../test/scheduling/journal_payment_filter_test.exs#L64) |
| Доставка и аналитика | Scheduling.Event → [Notifications.record/2](../../lib/ritmica/notifications.ex#L22), [Analytics.record/1](../../lib/ritmica/analytics.ex#L269) | Намерения доставки по правилам и аналитические события при наличии оснований | [Событие и журнал](../../test/channels/channels_test.exs#L363). Отправку аналитики не проверяли |
| Финансовое чтение и отчёт | VisitFinance → [Payments.visit_finance/3](../../lib/ritmica/payments/queries.ex#L103). Ledger → [journal/4](../../lib/ritmica/payments/queries.ex#L235), [Registries.list/4](../../lib/ritmica/registries.ex#L32). [Reports.branch/5](../../lib/ritmica/reports.ex#L9) и [Finance.cash_journal/5](../../lib/ritmica/reports/finance.ex#L8) | Карточка, касса и выручка по разным датам | [Быстрый остаток](../../test/scheduling/journal_booking_test.exs#L79), [D04 и D07](stage-05.md#матрица-расчётов-d07d08) † |
| Связанные задания | [DataExchange.import_file/5, process/2](../../lib/ritmica/data_exchange.ex#L29), [ShiftCancellations.confirm/5](../../lib/ritmica/shift_cancellations.ex#L63) → соответствующие worker | Проверка совместимости сохранённых аргументов из контракта | [XLSX](../../test/growth/reports_exchange_test.exs#L112), [снятие занятия](../../test/scheduling/groups_workplace_test.exs#L195), HN-07-02 |

## 1. Расчёт окна

```text
GET /form/availability                 WorkplaceLive.load_journal
  FormController → PublicBooking         window_services → window_slots
  Publication.with_form                  Windows.slots → Access.run(:journal)
  Scheduling.public_availability         Offers → BookingWeek.journal_slots
  available → Service.apply_policy       policy_groups → Service.apply_policy
  Offers → lock_performers(:read)        lock_readers до policy_groups
                 ↘                       ↙
                    BookingWeek.service_slots
           window → Projection.read_window → Calendar.free_windows
           starts → fits_offer? → {исполнитель, начало, конец}
                 ↙                       ↘
            JSON slots             уникальные полосы календаря
```

- **Входы.** На поддомене формы 1 [контроллер](../../lib/ritmica_web/controllers/form_controller.ex#L126) передаёт branch_id=1, service_id=1, performer_id=1, date=2026-12-15. У «Любого специалиста» значение [преобразуется в :any](../../lib/ritmica/public_booking.ex#L823). Указанная в передаче [строка 111](../../lib/ritmica/public_booking.ex#L111) обслуживает week, nearby, matches, time через read_week. Демо legacy попадает в [ветку date](../../lib/ritmica/public_booking.ex#L146), scope=:public. У активного индивидуального сценария добавляется фильтр пар. Журнал владельца Pro [получает](../../lib/ritmica_web/live/journal/workplace_live.ex#L932) window_service=1 как [1], видимых исполнителей, диапазон из одного дня и window_form=nil. [Права и опубликованность](../../lib/ritmica/scheduling/offers.ex#L60) различаются. При выборе формы журнал [сужает пары](../../lib/ritmica/scheduling/windows.ex#L693). Полного равенства при разных правах и скрытых предложениях ожидать нельзя.
- **Общий расчёт.** [День](../../lib/ritmica/scheduling.ex#L396) и [план](../../lib/ritmica/scheduling/booking_week.ex#L233) используют service_slots/5 при данном режиме. В Pro и Master [Projection.read_window](../../lib/ritmica/scheduling/projection.ex#L48) сразу читает [календарь](../../lib/ritmica/scheduling/calendar.ex#L66). Здесь нет INSERT брони, обновления кэша или задания. В другой ветке при отсутствии режима возможна [запись проекции](../../lib/ritmica/scheduling/projection.ex#L150). [Проверка старта](../../lib/ritmica/scheduling/booking_week.ex#L321) учитывает сетку, точные окна и минимальный срок. Быстрый путь без правил проверяет вместимость интервала с буферами. При записи доступность проверяется заново под блокировками.
- **Сверка.** GET с локальным разрешением хоста из [06](stage-06.md#u02) и SQL в BEGIN READ ONLY по org_1. Europe/Moscow, шаг 15 мин, горизонт 60 дней, минимальный срок до записи 0 мин, услуга 1 длится 60 мин, буферы 0, смена 09:00–18:00. На 15.12 нет ручных окон у исполнителя 1, занято 11:00–11:30 и 16:00–17:00. Старты включительно 09:00–10:00 (5), 11:30–15:00 (15), 17:00 (1). Итого **21**, первый 06:00–07:00 UTC. В [06](stage-06.md#u01) на экране журнала 21 кнопка. Заново сравнили все значения HTTP и Windows.slots/7 на эквивалентной тестовой смене. [Полоса](../../lib/ritmica_web/live/journal/workplace_live.ex#L840) занимает один шаг сетки, [editWindows](../../lib/ritmica_web/live/journal/workplace_live.ex#L1312) зависит от [can_open?](../../lib/ritmica/scheduling/windows.ex#L24). HN-02-02 и HN-06-01 остаются проблемами представления.

## 2. Подтверждение визита

```text
POST /form/bookings                         «Факт» → calendar-new
  PublicBookingController → PublicBooking     NewJournalEntry → BookingEditor.create
  book_contact → Bookings                      editor_create → Bookings.book
                    ↘                         ↙
                  book_as → Command.run("book")
             execute_book → BookingScope.lock_resources
              клиент и согласия → BookingAllocation.create_all
           правила → Occupancy.reserve → Booking → fund
             ├─ без резерва → Event.record(:confirmed) → доставка и аналитика
             └─ резерв → payment_hold=true → ждать исхода оплаты
           Projection.invalidate_spans → результат команды → ответ
```

[Публичный вход](../../lib/ritmica_web/controllers/public_booking_controller.ex#L7) через [PublicFormRequest](../../lib/ritmica_web/controllers/public_form_request.ex#L9) проверяет контекст, затем [тип, выбор, контакт и согласия](../../lib/ritmica/public_booking.ex#L314). [Гость](../../lib/ritmica/public_booking.ex#L722) идёт с :public_checkout, для аккаунта возможен абонемент. [Администратор](../../lib/ritmica_web/live/journal/new_journal_entry.ex#L245) сохраняет клиента и визит в общей транзакции. Редактор передаёт свою длительность и перерыв, проверяет :book и организацию FOR SHARE, оборачивает запись и отметки в [editor_create](../../lib/ritmica/scheduling/booking_editor.ex#L77) с отдельным подключом book. При успехе [journal_created](../../lib/ritmica_web/live/journal/new_journal_entry.ex#L225) возвращает [нужный день](../../lib/ritmica_web/live/journal/workplace_live.ex#L576).

[book_as](../../lib/ritmica/bookings.ex#L260) нормализует запрос. [Command.run](../../lib/ritmica/command.ex) внутри транзакции вызывающего кода занимает ключ организации, операции и команды в booking_commands. Тот же отпечаток возвращает сохранённые ID через replay, другой даёт idempotency_conflict. [Блокируются](../../lib/ritmica/scheduling/booking_scope.ex#L49) филиалы, занятия и исполнители. Для индивидуального визита проверяются [условия предложения](../../lib/ritmica/scheduling/booking_allocation.ex#L60), [Window.allowed_start?, permits? и Scheduling.fits?](../../lib/ritmica/scheduling/booking_allocation.ex#L148). Затем [занятость](../../lib/ritmica/scheduling/occupancy.ex#L16) и [визит со снимком](../../lib/ritmica/scheduling/booking_allocation.ex#L329). Для группы [считаются места](../../lib/ritmica/scheduling/booking_allocation.ex#L206). Конфликт возвращает ошибку всей партии.

[После выбора покрытия](../../lib/ritmica/scheduling/booking_allocation.ex#L430) статус confirmed у удерживаемого визита сам по себе не означает завершения брони. До оплаты не создаётся событие подтверждения. Без удержания [Event.record](../../lib/ritmica/scheduling/event.ex#L77) пишет booking_events, вызывает [DeliveryIntent](../../lib/ritmica/notifications/delivery_intent.ex#L120) и аналитику в транзакции. [Инвалидация](../../lib/ritmica/scheduling/projection.ex#L217) повышает ревизии затронутых строк, ставит задания для найденных проекций и вызывает уведомление journal_schedule. Отправка получателю и момент обновления других браузеров в этом этапе не измерялись.

## 3. Учёт оплаты

```text
Карточка → VisitFinance.cash                Публичный финальный шаг
  Payments.charge → payment.cash              BookingAllocation.fund → Payments.hold
                 ↘                            ↙
             new_attempt → Attempt + Route → Share[]
               ├─ cash → Settlement.succeed
               └─ reserve → payment сейчас и через 10 мин, expire через 15 мин
                      Worker / webhook → Inbox → Worker → settle → проверка
                                        ↓ при успехе
            succeeded → Transaction.cash_entry → Fiscal.charge → fulfill
               ├─ cash → карточка и касса
               ├─ живой резерв → снять удержание → событие confirmed
               └─ освобождённый резерв → поздний возврат
```

[Касса](../../lib/ritmica_web/live/journal/visit_finance.ex#L63) проверяет блок через in_block. [Transaction.managed](../../lib/ritmica/payments/transaction.ex#L9) берёт FOR NO KEY UPDATE на организации, проверяет роль. [charge](../../lib/ritmica/payments.ex#L170) проверяет ключ, доступность визитов, способы оплаты, отсутствие активной доли. [new_attempt](../../lib/ritmica/payments.ex#L313) вычитает сертификат для cash и link, сверяет плательщика, валюту и сумму. [Попытка, маршрут и доли](../../lib/ritmica/payments.ex#L402) сохраняются до расчёта. Наличные сразу вызывают succeed, ссылка получает задание payment. После успеха [LiveComponent](../../lib/ritmica_web/live/journal/visit_finance.ex#L120) обновляется и отправляет процессу :visit_changed.

[Резерв](../../lib/ritmica/payments.ex#L40) зависит от политики услуги, денежного остатка и магазина. [Публичный результат](../../lib/ritmica/payments.ex#L77) содержит попытку либо ID визитов. [Задания](../../lib/ritmica/payments.ex#L464) создаются в транзакции. [Webhook](../../lib/ritmica/payments.ex#L275) отдельно вставляет inbox с [уникальностью](../../priv/repo/migrations/20261209125100_scope_payment_inbox_deduplication.exs#L15) и ставит задачу для новой строки. [Worker](../../lib/ritmica/payments/worker.ex#L214) получает состояние, [Settlement](../../lib/ritmica/payments/settlement.ex#L12) под блокировкой организации перечитывает попытку, проверяет реквизиты и сумму, пропускает терминальный повтор. При истечении или начале визита сначала освобождает резерв. [Успех](../../lib/ritmica/payments/settlement.ex#L95) даёт проводку, [чек](../../lib/ritmica/payments/fiscal.ex#L152) и исполнение. Для автоматического чека ставится receipt. [Завершение удержания](../../lib/ritmica/bookings.ex#L385) блокирует визиты по ID. Проверка статуса по [reference](../../lib/ritmica/payments.ex#L96) не инициирует списание.

**Сверка D04.** Повторный SELECT в org_1 по bookings.id=1 → payment_shares.booking_id → payment_attempts.id → cash_entries и payment_receipts по attempt_id. Услуга **2**, 15.12 в 11:00–11:30 МСК, confirmed без удержания. Активная доля, попытка 1 cash succeeded, приход charge 14.12 в 10:39 МСК, чек settlement review. Все пять сумм по 190000 коп. В [карточке 05](stage-05.md#оплата-контрагент-и-остатки) остаток нулевой. Фискализация остаётся на сверке. Новых операций на демо не создавали.

## Сверка контрактов и границ

| Контракт | Что установлено на ebbcdf7 |
|---|---|
| [Журнал](../archive/decomposition/code-decomposition-contracts.md#L3) | [Открытие визита](../../lib/ritmica_web/live/journal/workplace_live.ex#L661) и [история](../../lib/ritmica_web/live/journal/workplace_live.ex#L990) совпали. Комментарий и перенос принадлежат VisitComment и JournalMove. Устаревшие три строки — HN-07-05. |
| [Публичная форма](../archive/decomposition/code-decomposition-contracts.md#L108) и [каталог](../archive/decomposition/code-decomposition-contracts.md#L47) | Контроллеры разделены как описано. [Редактор услуги](../../lib/ritmica_web/live/studio/catalog_section.ex#L256) синхронизирует предоплату при изменении флага. [Финансы](../../lib/ritmica_web/live/finance/finance_live.ex#L323) меняют её через set_prepaid. Общей проверки противоречивых способов нет, HN-07-01. |
| [Транзакционные команды](../archive/decomposition/code-decomposition-contracts.md#L139) | [Перенос](../../lib/ritmica/scheduling/reschedule.ex#L30) у сотрудника под FOR SHARE, у клиента через OrganizationStorage.run и внутренний Repo.transact. Новая запись, перенос доли и покрытий, событие выполняются [вместе](../../lib/ritmica/scheduling/reschedule.ex#L86). [Исправление посещения](../../lib/ritmica/scheduling/attendance_correction.ex#L55) проверяет ревизию и слепок, [берёт организацию и визит](../../lib/ritmica/scheduling/attendance_correction.ex#L103) и публикует обновление после успеха. |
| [Учёт денег](../archive/decomposition/code-decomposition-contracts.md#L147) и [чтение](../archive/decomposition/code-decomposition-contracts.md#L122) | Порядок в схеме 3 совпал. [financial_read](../../lib/ritmica/payments/queries.ex#L228) использует FOR SHARE. Возрастание ID — значение по умолчанию. [Ledger](../../lib/ritmica_web/live/finance/ledger.ex#L18) также поддерживает newest, тогда [курсор](../../lib/ritmica/payments/queries.ex#L245) использует строго меньше. Стоит уточнить оба направления при обновлении таблицы. |
| [Серверные границы](../archive/decomposition/code-decomposition-contracts.md#L96) | Старые примеры аргументов Oban без организации возвращают unsupported_job. [OrganizationJobs.args](../../lib/ritmica/organization_jobs.ex#L12) для целого ID добавляет версию и организацию. Платёжный worker имеет свой формат. Отдельно проверены действующие формы заданий, HN-07-02. |

**Что менять локально.** Для HN-07-01 удаление одной проверки в настройках оставляет второй путь записи. Правило нужно применять и к сохранённому снимку до подтверждения. Для HN-07-03 [быстрый остаток](../../lib/ritmica/scheduling/journal.ex#L42) и [детали](../../lib/ritmica/payments/queries.ex#L124) требуют одинаковой трактовки статусов, хотя читают разный объём данных. Полная загрузка деталей ради всплывающей карточки здесь избыточна. Для HN-07-04 точка разделения — [завершение удержания](../../lib/ritmica/bookings.ex#L385), вызываемое при успехе и освобождении. Вынесение этой операции убирает обратный вызов из Settlement в Bookings, оставляя транзакцию у инициатора. Объём и тесты каждого предложения — в [карточках](findings.md#hn-07-03--остаток-к-оплате-вычисляют-два-модуля).

**Что сохранить.** В чтении [BookingWeek](../../lib/ritmica/scheduling/booking_week.ex#L359) и записи [Window.allowed_start?](../../lib/ritmica/scheduling/window.ex#L72) приходится согласованно менять горизонт, уведомление, сетку и точные старты. У чтения есть пакетная подготовка интервалов. У записи есть актуальные блокировки и собственная проверка занятости. Оставить обе проверки и сравнивать результаты на границе срока, с буферами, при ручных окнах и после конкурентной записи. [Контроль границы](../../test/scheduling/master_pro_test.exs#L189) и три проверки T01 не доказывают равенство на всех датах и режимах.

## Метод и фактические проверки

- Исходная папка Ritmica, docs/harnexus-audit, ebbcdf79b473466ae5b4550fd34db722bb4c8dc5. После git fetch origin команда git rev-list --left-right --count HEAD...origin/develop дала 0/0. До старта изменены development/HANDOFF.md, README.md, development/README.md, не отслеживаются development/client-research/ и development/harnexus-audit/. Правки 07 только в каталоге аудита.
- Codebase Memory, проект Ritmica по root_path. watch выключен, выполнены index_repository, index_status, search_graph и trace_path. Например, journal_slots → lock_readers, policy_groups, service_slots. Для нескольких Elixir-клауз индекс показывает последнюю строку, поэтому вызовы сверены по исходникам. HarNexus — ./catalog info matt-pocock и ./catalog read matt-pocock improve-codebase-architecture, версия dc4eb4d. Применены поиск повторных правил, проверка последствий удаления модуля и сравнение вариантов. Для независимого чтения использован GPT-6.3 Astra. Из-за ограничения ТЗ одним модулем дополнительные навыки и обсуждение реализации пропущены. Схемы сохранены локально без внешних CDN.
- Один процесс beam.smp слушал 127.0.0.1:4000. GET /health/ready в начале и конце — 200 ready. SHA запущенного демо отдельно не подтверждён. Yaak запущен, list_workspaces вернул пустой список, получить окружение не удалось. Только локальные GET через curl, сверка БД демо в транзакции только для чтения. Экранные наблюдения — из 02, 05 и 06. Публичный контур ограничен API формы и поддоменом.
- Проверены /tmp/hn-env.sh, config/runtime.exs, PostgreSQL 17 в ritmica-hn-test, привязка 127.0.0.1:32769 и max(version)=20261211001000 в ritmica_test. Перед каждой командой загружалось окружение и сверялась тестовая БД. **21 штатный тест и 3 диагностические проверки, 0 падений.** Ниже четыре отдельных запуска, затем проверка из [протокола](evidence/07/probes.md). Повторные и промежуточные диагностические прогоны в сумму не включены.

```bash
source /tmp/hn-env.sh
mix test --max-cases 1 test/scheduling/master_pro_test.exs:58 test/scheduling/journal_windows_test.exs:9 test/scheduling/bookings_test.exs:10 test/scheduling/booking_editor_test.exs:16 test/channels/channels_test.exs:363 test/payments/payments_test.exs:352:532:280
mix test --max-cases 1 test/scheduling/journal_booking_test.exs:79 test/scheduling/journal_payment_filter_test.exs:64 test/foundation/organization_storage_test.exs:179 test/scheduling/groups_workplace_test.exs:195 test/growth/reports_exchange_test.exs:112 test/payments/payments_test.exs:847 test/scheduling/master_pro_test.exs:189 test/scheduling/bookings_test.exs:109
mix test --max-cases 1 test/scheduling/journal_live_test.exs:417:492:852
mix test --max-cases 1 test/payments/payments_test.exs:621
```

| Прогон | Seed | Выполнено | Исключено |
|---|---:|---:|---:|
| Окна, запись, HTTP и деньги | 861932 | 9 | 46 |
| Покрытия, фон, перенос и граница срока | 167139 | 8 | 51 |
| Комментарий, коррекция и перенос | 669590 | 3 | 15 |
| Закрытие смены | 822268 | 1 | 15 |
| Диагностика, повтор по сохранённому протоколу | 745540 | 3 | 16 |

Ограничения — аудит трёх цепочек, без полного обзора всех модулей, внешнего провайдера, реальных доставок, анализа существующей очереди и проверки настройки из браузера. Подтверждён серверный путь предоплаты. Частота конфликта на рабочих данных неизвестна.

## Передача 08

Сначала сверить [правила](relay.md), [ТЗ 08](README.md#08-корректность-phoenix-liveview-и-otp), контейнер и файл окружения. В ritmica_test начать с `source /tmp/hn-env.sh && mix test --max-cases 1 test/scheduling/concurrency_test.exs`, затем отдельно `source /tmp/hn-env.sh && mix test --max-cases 1 test/payments/concurrency_test.exs`. Повторить [создание, перенос и отмену в четырёх представлениях Pro и Master](stage-03.md#j01-j02-и-j04-один-визит-в-четырёх-представлениях). Для переподключения учитывать VisitComment и JournalMove. Для T03–T06 различать сокращённые и действующие аргументы Oban. Для T05 отличать статус confirmed от события подтверждения, использовать HN-07-01 как готовое доказательство. На 13 передать идею встроенной подсказки HN-07-01 и ограничение имитации 422 из [06](stage-06.md#u02).

Команда — «Выполни только этап 08 аудита Ritmica по development/harnexus-audit/README.md и relay.md, начни с передачи stage-07.md».
