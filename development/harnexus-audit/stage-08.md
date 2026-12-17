# 08 · Корректность Phoenix, LiveView и OTP

14 декабря 2026, 12:39–12:52 МСК (UTC+3). Ветка `docs/harnexus-audit`, SHA `ebbcdf79b473466ae5b4550fd34db722bb4c8dc5`. После fetch расхождение с origin/develop 0/0. До начала изменены HANDOFF.md, README.md, development/README.md, локально добавлены development/client-research/ и каталог аудита. Изменения этапа только в каталоге аудита, включая [уточнение про medium для 09–13](relay.md).

**Итог по T02–T07** — 6 сценариев, из них 4 проверены, 2 с отклонениями, 0 заблокировано. Прошли 64 целевых теста проекта и 4 отдельные диагностики. Последние фиксируют в том числе ошибочное поведение. При отмене визита из другого процесса открытая карточка может остаться в состоянии «Ожидается». Для администратора самое полезное изменение — сразу показать факт отмены, сохранив черновик. [Карточки HN-08-01…03](findings.md#hn-08-01--открытая-карточка-показывает-ожидается-после-отмены).

## T02. Журнал и переподключение

| Инвариант и реализация | Наблюдение |
|---|---|
| Повторный вход загружает разрешённый филиал и день из URL. [mount](../../lib/ritmica_web/live/journal/workplace_live.ex#L38) подключает Oban только при connected?, [handle_params](../../lib/ritmica_web/live/journal/workplace_live.ex#L88) передаёт параметры в [refresh и load](../../lib/ritmica_web/live/journal/workplace_live.ex#L625). | [Возврат к журналу](../../test/scheduling/journal_live_test.exs#L258) и [недельный вид](../../test/scheduling/journal_live_test.exs#L338) прошли. При новом mount с тем же URL сохранены день, форма и фильтр проверяемой услуги в соответствующих сценариях. Смена филиала через меню создаёт новый URL, см. [HN-02-01](stage-02.md). |
| При обновлении списка снимается прежняя подписка. [Journal.list](../../lib/ritmica_web/live/journal/workplace_live.ex#L789) заново собирает строки и [assigns](../../lib/ritmica_web/live/journal/workplace_live.ex#L908). На этом пути нет LiveView streams. | [Диагностика окон](evidence/08/probes.md#L117) показала ноль подписок процесса на Windows.topic после обоих mount. После бронирования 10:00 сообщение только в PubSub не убрало старт, как и сообщение для другого филиала. При передаче journal_schedule для организации старт исчез. HN-08-02. Задержку и стоимость перечитывания здесь не измеряли. |
| Открытый визит должен отражать состояние записи. [Подписка на визит](../../lib/ritmica_web/live/journal/workplace_live.ex#L675) активна, но [фильтр](../../lib/ritmica_web/live/journal/workplace_live.ex#L530) игнорирует обновления расписания при открытой карточке. | [Отмена из контекста](evidence/08/probes.md#L149) дала cancelled в БД и «Ожидается» на экране LiveView. Новый mount и контрольное сообщение в Visit.topic показали «Отменён». HN-08-01. |
| Ввод новой записи сохраняется при обновлении. [NewJournalEntry](../../lib/ritmica_web/live/journal/new_journal_entry.ex#L11) сбрасывается при изменении исходных данных, доступа или филиала. [Форма](../../lib/ritmica_web/live/journal/new_journal_entry.html.heex#L4) имеет ID и phx-change, а [BookingEditor](../../priv/static/workplace/booking-editor.js#L1) хранит ожидающую отправку в памяти по пользователю и URL. | [Два mount с повтором edit](evidence/08/probes.md#L175) сохранили тестовое имя и день после обновления. [Повтор неподтверждённой команды](../../test/scheduling/journal_live_test.exs#L808) дал один визит и одну занятость. В [Node](evidence/08/probes.md#клиентские-обработчики) повтор ушёл один раз с прежним ключом, после ответа и на другом URL повторов не было. Перезагрузка всей страницы не проверялась как способ восстановления новой записи. |
| [VisitComment](../../lib/ritmica_web/live/journal/visit_comment.ex#L10) сверяет ревизию. У [формы](../../lib/ritmica_web/live/journal/visit_comment.html.heex#L13) выключено штатное восстановление. [CommentDraft](../../priv/static/workplace/comment-draft.js#L27) использует память и sessionStorage с ключом пользователя, организации и визита. | [Смена вкладки, конфликт и повтор](../../test/scheduling/journal_live_test.exs#L338) сохранили черновик и чужой текст, две принятые правки дали два события. В Node после очистки памяти восстановлен текст только своего визита, неподтверждённая отправка повторена с исходной ревизией и ключом, подтверждение очистило хранилище. |
| [JournalMove](../../lib/ritmica_web/live/journal/journal_move.ex#L11) хранит предложение в компоненте, [подтверждение](../../lib/ritmica_web/live/journal/journal_move.ex#L46) требует совпадения ключа. | После нового mount предложение 12:00 исчезло, исходное 10:00 осталось. [Конфликт и занятое время](../../test/scheduling/journal_live_test.exs#L852) не изменили исходный визит. [Создание двумя администраторами](../../test/scheduling/journal_live_test.exs#L715) оставило проигравшему черновик. |

Границы проверки — реальные процессы Phoenix.LiveViewTest и Registry, явная передача сообщения Oban процессу и ручной повтор параметров при новом mount. В Node вызваны реальные обработчики с заменой DOM и транспорта. Доставку PostgreSQL NOTIFY после коммита, обрыв настоящего WebSocket во время отправки, восстановление фокуса и весь браузерный цикл не проверяли. Следующая проверка — в двух тестовых сессиях прервать связь между submit и ответом, вернуть связь, сравнить ключ, URL, ввод, количество визитов и событий. Отдельно проверить отмену из публичной формы с открытой карточкой.

### J01–J04. Повтор цикла

[Протокол](evidence/08/probes.md#цикл) повторяет [03](stage-03.md). Владелец Pro со сменой и Master с ручным окном 09:00–16:00, день +7, услуга 30 минут с буферами по 15. В каждой ячейке один и тот же результат для обоих режимов. A и B обозначают разные ID. Знак «–» означает пустую выборку.

| Шаг | Свободно из 10:00 и 12:00 | [Журнал](../../lib/ritmica/scheduling/journal.ex#L15) | [История](../../lib/ritmica/scheduling/journal.ex#L287) | [Реестр](../../lib/ritmica/network_records.ex#L23) | [Обзор в 09:00](../../lib/ritmica/scheduling/branch_day.ex#L54) |
|---|---|---|---|---|---|
| До | оба | – | – | – | – |
| Создать A | 12:00 | A подтверждён | A подтверждён | A подтверждён | A 10:00 |
| Перенести A → B | 10:00 | B подтверждён | A отменён, B подтверждён | A отменён, B подтверждён | B 12:00 |
| Отменить B | оба | B отменён | обе отменены | обе отменены | – |

Для каждого чтения сверены ID и начало, для первых трёх представлений также статус. Исполнитель проверен везде, кроме [проекции реестра без performer_id](../../lib/ritmica/network_records.ex#L278). Это вызовы контекстов в Sandbox без сохранения демо-визитов. Сетевой интерфейс Master не проверялся.

### Транзакции и ограничения

| Что защищено | Реализация и проверка |
|---|---|
| Повтор команды и неверный ввод | [Публичный вход](../../lib/ritmica/public_booking.ex#L314), [административный вход](../../lib/ritmica_web/live/journal/new_journal_entry.ex#L245), [нормализация 1–104 запросов](../../lib/ritmica/scheduling/booking_allocation.ex#L451), [транзакция с авторизацией](../../lib/ritmica/organization_storage.ex#L49). [Command](../../lib/ritmica/scheduling/command.ex#L19) ограничивает ключ, сверяет отпечаток и вызывает replay. [Повтор](../../test/scheduling/bookings_test.exs#L10) и [публичная запись в нужную студию](../../test/foundation/organization_storage_test.exs#L135) прошли. |
| Последнее место и индивидуальная занятость | [Блокировка ресурсов](../../lib/ritmica/scheduling/booking_scope.ex#L49) и [сумма мест](../../lib/ritmica/scheduling/booking_allocation.ex#L206) защищают вместимость в приложении. [Группа](../../test/scheduling/concurrency_test.exs#L35), пакет, [два филиала](../../test/scheduling/concurrency_test.exs#L142), Master, лист ожидания и точное предложение прошли. В межфилиальной гонке один успех, один unavailable, прямой вызов Occupancy.reserve также отклонён. [Неполный пакет](../../test/scheduling/bookings_test.exs#L87) не сохранился. |
| Перенос, отмена, списание | [Перенос](../../lib/ritmica/scheduling/reschedule.ex#L55) блокирует и проверяет оригинал, [отмена](../../lib/ritmica/scheduling/booking_transition.ex#L71) требует причину, проверяет версию, меняет финансирование, занятость и событие в одной команде. [Конфликт](../../test/scheduling/bookings_test.exs#L109) сохранил оригинал, [оплаченный перенос](../../test/payments/payments_test.exs#L583) сохранил распределение. [Абонемент](../../lib/ritmica/passes.ex#L185) проверяет остаток под блокировкой. [Последнее посещение и оплата](../../test/payments/concurrency_test.exs#L11) не задвоились. [Возврат посещения](../../test/payments/payments_test.exs#L731) и [сертификат](../../test/payments/payments_test.exs#L847) прошли. |

В ritmica_test прочитаны pg_indexes и pg_constraint для **public**. Первичный ключ booking_commands — organization_id, operation, key. [Исключение пересечений](../../priv/organization_storage/v1.sql#L3035) performer_occupancies_no_overlap использует GiST по организации, исполнителю и полуоткрытому интервалу для active, без филиала. Уникальность bookings(session_id, customer_id) относится к confirmed/completed, сумму мест не ограничивает. Для платежей уникальны активная доля по booking_id, cash_entries.reference и [входящее событие](../../priv/repo/migrations/20261209125100_scope_payment_inbox_deduplication.exs#L15) по организации, магазину, событию и внешнему ID. Сравнение физических схем студий передано 09.

## T03. Проекции, лист ожидания и очистка

[Супервизор](../../lib/ritmica/application.ex#L6) запускает Repo, PubSub, Oban и Endpoint с one_for_one. [Очереди и cron](../../config/config.exs#L21) проверены по коду. В тестах Oban manual, поэтому результаты perform и транзакций не доказывают работу планировщика после рестарта узла.

- [Projection](../../lib/ritmica/scheduling/projection.ex#L278) принимает version=1, organization_id, id, revision. Старая ревизия не публикуется, отсутствующая строка завершает работу. [Старый worker](../../test/scheduling/availability_test.exs#L205), [два холодных чтения](../../test/scheduling/concurrency_test.exs#L392) и [смена часового пояса](../../test/foundation/organization_storage_test.exs#L356) прошли.
- [Waitlist](../../lib/ritmica/waitlist.ex#L275) перед отправкой проверяет окно и переводит pending в unknown. Accepted ведёт к сверке через 60 секунд до 30 минут. [Тест](../../test/growth/operations_workplace_test.exs#L459) подтвердил delivered без повторной отправки и отказ при занятом окне. Остановка процесса между claim и вызовом адаптера не проверена. [Закрытие смены](../../lib/ritmica/shift_cancellations/execution.ex#L9) продолжает pending до done, [устаревший план и возобновление](../../test/payments/payments_test.exs#L621) прошли.
- [Undo.Prune](../../lib/ritmica/undo/prune.ex#L14) идёт по 100 организаций, [Media.prune](../../lib/ritmica/publication/media.ex#L189) отдельно обходит студии. [Выбор схемы](../../test/foundation/organization_storage_test.exs#L99) прошёл. При искусственной версии 99 [обе задачи вернули :ok](evidence/08/probes.md#L215), хотя доступ к схеме вернул ошибку. HN-08-03. Фактическое накопление данных и повтор после исправления схемы не измерялись.

## T04. Доставка и вход

- [Системная почта](../../lib/ritmica/mail.ex#L144) отделяет захват от отправки. [Тест](../../test/channels/email_challenges_test.exs#L155) дал одну задачу на два вызова, после временного отказа snooze 30, затем accepted без полезной нагрузки и один delivered на две квитанции. Неопределённый ответ переводится в unknown. [Проверка кода](../../lib/ritmica/email_challenges.ex#L280) и [вход через форму](../../lib/ritmica/client_login/email_identity.ex#L74) прошли [двойное использование](../../test/channels/email_concurrency_test.exs#L84) и [смену токена](../../test/channels/email_identity_test.exs#L47). Отдельный сбой задач истечения [кода](../../lib/ritmica/email_challenges.ex#L411) и [заявки на смену почты](../../lib/ritmica/client_login/email_identity.ex#L674) не имитировали.
- [Уведомления](../../lib/ritmica/notifications/delivery_attempt.ex#L13) сверяют состояние визита, после зависшего sending переходят в unknown, accepted ведёт к сверке. [Неопределённая доставка](../../test/channels/channels_test.exs#L590), [старые напоминания](../../test/channels/channels_test.exs#L466) и [одинаковые ID двух студий](../../test/foundation/organization_storage_test.exs#L179) прошли.
- [Кампании](../../lib/ritmica/campaigns.ex#L261) повторно проверяют согласие, [тест](../../test/growth/crm_test.exs#L19) прошёл после отзыва согласия и рестарта обработки. [Аналитика](../../lib/ritmica/growth/analytics_worker.ex#L26) ищет потерянный ответ, [проверены восстановление и отказ импорта расходов](../../test/growth/analytics_test.exs#L30). Отправка кампании и конверсии вызывается внутри транзакции. Время удержания блокировок при медленном провайдере неизвестно. Внешние провайдеры не использовались.

## T05. Webhook и статус платежа

[Контроллер](../../lib/ritmica_web/controllers/payment_controller.ex#L4) → [вставка Inbox и постановка в одной транзакции](../../lib/ritmica/payments.ex#L275) → [получение объекта у тестового провайдера](../../lib/ritmica/payments/worker.ex#L214) → [блокировка организации](../../lib/ritmica/payments/transaction.ex#L15) → [сверка суммы, режима, магазина, ссылки и конечного состояния](../../lib/ritmica/payments/settlement.ex#L12). [Status](../../lib/ritmica/payments.ex#L96) читает по маршруту попытки, кассовая оплата исключена.

[Два webhook, ранний успех и запоздалый pending](../../test/payments/payments_test.exs#L280) дали один Inbox, один приход, один чек и три события на три записи. До успеха все три имели payment_hold и ноль событий. Статус строки confirmed сам по себе не доказывает отправку события. [Поздняя оплата](../../test/payments/payments_test.exs#L352) дала refund_due и HTML 200, место осталось у следующего клиента. [Два магазина](../../test/payments/payments_test.exs#L75) дали 150000 и 270000 копеек при совпадающем внешнем ID. [Повтор возврата](../../test/payments/payments_test.exs#L443) прошёл. Сохраняются отдельные выводы [HN-07-01 и HN-07-02](stage-07.md) про пропуск обязательной предоплаты при onsite и отказ старым аргументам. В 08 использованы задания действующих производителей.

## T06. Отчёты и обмен

- [Nightly](../../lib/ritmica/reports/nightly.ex#L26) берёт транзакционную блокировку по организации и филиалу, [срез](../../lib/ritmica/reports/nightly.ex#L98) не повторяется за прежнюю границу. [Двойной запуск](../../test/growth/report_cards_test.exs#L156) и [одинаковые ID](../../test/growth/report_cards_test.exs#L451) прошли.
- [Экспорт отчёта](../../lib/ritmica/reports/exports.ex#L80) блокирует файл, повторяет проверку прав, завершённый файл не генерирует повторно. [Проверены](../../test/growth/report_cards_test.exs#L15) pending, Excel, запрет после отзыва, failed без содержимого и истечение. Сбой на [последней попытке](../../lib/ritmica/reports/exports.ex#L293) проверен только по коду.
- [Импорт](../../lib/ritmica/data_exchange/import_execution.ex#L10) берёт до 50 оставшихся строк, пропускает готовые, [скачивание](../../lib/ritmica/data_exchange.ex#L78) повторяет авторизацию. [Повтор и отзыв](../../test/growth/reports_exchange_test.exs#L112), [смешанные результаты и границы филиала](../../test/growth/operations_workplace_test.exs#L313) прошли. [Календарь](../../lib/ritmica/calendar_feed.ex#L71) проверен на [UID после двух переносов, отмену и отзыв](../../test/channels/channels_test.exs#L399) и [изоляцию студий](../../test/foundation/organization_storage_test.exs#L309).

## T07. Адрес и DNS

[PermanentCheck](../../lib/ritmica/site_addresses/permanent_check.ex#L120) принимает результат для актуальных job_id и attempt, сохраняет прошлый успех при временном сбое. [Повтор, устаревшие задачи](../../test/foundation/organization_provisioning_test.exs#L124) и [показ причины и срока](../../test/channels/permanent_address_card_live_test.exs#L66) прошли. [RegRu](../../lib/ritmica/site_addresses/reg_ru.ex#L31) различает постоянный адрес и обычный, для постоянного при конфликте возвращает cancel. [Тестовый адаптер](../../test/foundation/platform_integrations_test.exs#L211) подтвердил повтор без перезаписи чужой записи, [проверка DNS](../../test/foundation/dns_verifier_test.exs#L11) — контроль CNAME и набора A/AAAA. Реальные DNS и TLS не менялись.

## Окружение и прогоны

Во время начальной сверки хост перезапустился. Утраченный временный контейнер восстановлен по [CI](../../.github/workflows/backend.yml#L74) на 127.0.0.1:32769, PostgreSQL 17, ritmica_test, версия 20261211001000. Файл окружения создан заново с закрытыми правами. На сохранённом томе ritmica-demo-data штатный scripts/demo.sh запустил один экземпляр на 4000, база на 32768. Первый процесс завершился после успешной проверки. Повторный запуск через временный пользовательский сервис ritmica-hn-demo с тем же scripts/demo.sh вернул 200 ready на GET /health/ready. Автозапуск не настраивался. Yaak MCP после запуска приложения отсутствовал в доступных инструментах, окружение не выбрано. Для готовности использован локальный curl. HTTP-тесты вызывали Endpoint внутри BEAM.

HarNexus — ./catalog info elixir-phoenix-skills, версия 386a67a. Через ./catalog read последовательно применены phoenix-liveview-essentials для mount, формы и переходов, liveview-streams для проверки списков, otp-essentials для надзора и повторов, ecto-essentials для транзакций. Индекс Ritmica обновлён при выключенном watch, результаты сверены с исходниками. Для восстановления формы Context7 предоставил ближайшую 1.1.1, точная реализация 1.1.35 сверена в deps/phoenix_live_view/assets/js/phoenix_live_view/view.js, getFormsForRecovery.

[Команды](evidence/08/probes.md#целевые-тесты-проекта) перечислены в порядке запуска. Везде max-cases 1. Полный набор не запускался.

| Выборка | Seed | Прошло | Сбоев |
|---|---:|---:|---:|
| Гонки расписания | 452178 | 9 | 0 |
| Гонки платежей | 618432 | 2 | 0 |
| Журнал, визиты, обзор | 984790 | 12 | 0 |
| Проекции, доставка, аналитика | 9267 | 18 | 0 |
| Оплата, обмен, срезы и DNS | 967938 | 16 | 0 |
| Отчёт, импорт, окна, повтор | 615722 | 5 | 0 |
| Почта и вход | 96324 | 2 | 0 |

Отдельные диагностики при первом запуске не скомпилировались из-за пропуска импорта ConnTest во временном файле. После исправления 4/4 прошли с seed 875284 и 217710. Финальный повтор из Markdown с дополнительной проверкой выбранной услуги прошёл с seed 796045, также подтверждены цикл и Node.

## Передача 09

Команда — «Выполни только этап 09 аудита Ritmica по development/harnexus-audit/README.md и relay.md, начни с передачи stage-08.md». GPT‑6.3 Astra, medium для 09–13. После сверки Git и окружения первый замер — в ritmica_test через телеметрию Repo посчитать SQL при [загрузке дня](../../lib/ritmica_web/live/journal/workplace_live.ex#L720) с одним и несколькими визитами, отделив подготовку фикстур и холодную проекцию. Затем [поиск клиента](../../lib/ritmica/customers.ex#L132), [окна формы](../../lib/ritmica/public_booking.ex#L146), [отчёт филиала](../../lib/ritmica/reports.ex#L9). Сверить перечисленные выше ограничения public с фактической схемой студии. Не применять миграции.

Для 11 оставить проверки ролей T04–T06. Для 12 — обрыв связи при сохранении, доставка после коммита, сбой между захватом и отправкой, последняя попытка экспорта. Для 13 сохранить предложение HN-07-01 про подсказку у предоплаты, оговорку про искусственный [422 на этапе 06](stage-06.md#u02) и предложение HN-08-01 про отмену в открытой карточке.
