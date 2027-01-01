# Этап 10. Публикации, расписание и визиты

[ТЗ](../../../docs/specs/relations-spec.md#stage-10) · [очередь](../../relations/README.md) · [PR 15](https://github.com/ShafranovKirill/Ritmica/pull/15) · [код измерителя](profile.exs)

01.01.2027, codex/relix-adoption. Чистое дерево и origin на 1727af9fe03e25eba64338d97d3dc163c5f85540. У принятой A+S+P+C+D прошли [55 профильных тестов](https://github.com/ShafranovKirill/Ritmica/actions/runs/53061414731). В [Backend этапа 9](https://github.com/ShafranovKirill/Ritmica/actions/runs/53061422587) отдельно отмечены BusinessAuditTest:5, Pro 360 workplace_test.exs:481 и report_cards_test.exs:316 на 1 января. Последний [воспроизведён до D](https://github.com/ShafranovKirill/Ritmica/actions/runs/53061004734/job/164305723642).

## Исходные данные

[Три серии visits-v1](stage-10-old/README.md) сняты [до изменения потребителей](https://github.com/ShafranovKirill/Ritmica/actions/runs/53062739111) на 5f506e02. Ubuntu 24.04, PostgreSQL 17, Elixir 1.19.5, OTP 28.4.2, Relix v0.1.0 f9bc00f6542f92cb56b8dc45799107b740d3e5e2. В каждой из двух компаний опубликована форма day. В Master один исполнитель и ручное окно, в Pro 1, 10 и 100 исполнителей со сменами. У каждого визит в 10 часов. Проверяем 38 слотов на исполнителя, следующую пустую дату, карточки журнала, ревизию редактора и число событий по выданной ссылке. В V6 измеряется чтение фактов и расчёт AvailabilityBuild в системной области без захвата и публикации задания. Сам воркер проверяется отдельно тестами перестроения. Пять прогревов, 40 измерений, лимиты SQL по строкам V1–V7 составляют 14, 15, 9, 16, 9, 8, 15. План и размер результата для каждого N сохранены в stage-10-old/plans.

## Карта перехода

[Инвентаризация](stage-01.md) · [вызовы](calls.tsv) · [таблицы](tables.tsv) · [реестры](../../../docs/modules/relations/README.md) · [контрактные тесты](../../../test/scheduling/visit_relations_test.exs). Из 380 экспортов четырёх владельцев выделены вопросы о связях. Преобразование текста, расчёт интервалов, проверка токена, подпись, фильтры Ecto до исполнения запроса и запись остаются у владельцев. Реестры используют версии 1. Видимые ссылки проходят page, зависимости под блокировками и полный состав проходят grouped. Источник direct относится к фактическим строкам владельца. Одноразовая проекция действует синхронно и не даёт прав повторного чтения.

| Владелец и потребители | Направления | Проверки |
| --- | --- | --- |
| Publication. Редактор, ссылки, окно журнала, публичный адрес, ClientLogin, фото | editor_forms, editor_versions, live_version, form_locations, window_forms, selected_classes, location_services, location_staff, gallery_services, gallery_staff | publication_workplace, classic_booking, individual_booking, visit_relations |
| Public. Дневной запрос, предпросмотр, клиентская история, получатель календаря | published_staff, preview_staff, client_visits, calendar_owner | channels, read_profile, visit_relations |
| VisitData. Единый день, воркер, занятость, квитанция, допуск к оплате | schedule_rules, schedule_windows, busy_performers, reserved_time, receipt_visits, payment_visits, benefit_locations | availability_read, availability_changes, availability_rebuild, master_pro, concurrency |
| Visits. Журнал, история, карточки и календарь | journal_staff, journal_bookings, booking_customers, booking_staff, booking_services, booking_spaces, booking_sessions, booking_events, calendar_bookings, calendar_classes | journal_live, journal_booking, bookings, channels |
| Visits. Создание, повтор, серия, участники, резервы, смены, пост свободных окон | quoted_version, day_staff, candidate_staff, locked_classes, created_visits, replayed_visits, series_sessions, locked_sessions, session_participants, public_sessions, reservations, shift_sessions, shift_visits | bookings, concurrency, groups_workplace, booking_reservations, journal_windows, shifts |
| Visits. Очередь и заметки | waiting, candidates, invitations, location_notes, performer_notes, service_notes, customer_notes, booking_notes, session_notes, series_notes, pass_notes, certificate_notes | channels, bookings, visit_relations |

## Команды и права

- Редактор проходит manage. В списке форм адрес и основная форма читаются один раз. Для ссылок версии загружаются по компании и индексируются по паре формы и версии, пути локаций загружаются одной выборкой. Публикация, повтор и отзыв зависят от ревизии, состояния и адреса. Прямое изменение пары обошло бы эти условия.
- У публичного чтения проверяются действующая версия, адрес, видимость локации и предложения. У предпросмотра остаётся отдельный допуск редактора. Галерея, карта и фото используют разрешённые предложения. Сессия клиента и права сотрудника не взаимозаменяемы. Ссылка календаря требует действующего маршрута, повторной авторизации аккаунта и блокировки ссылки. Выпуск и отзыв изменяют токен, маршрут и аудит вместе.
- Список визитов при повторе проверяется одним запросом в области сотрудника. Для клиента отдельно блокируется полный набор доступных локальных карточек через Scheduling.Scope. Отсутствие хотя бы одной связи отклоняет весь результат. Возвращается исходный порядок. Отдельная запись, серия, перенос, резерв, смена, очередь и заметка требуют проверки состояния и побочных эффектов. Обход через attach или detach закрыт.
- В расчёте дня правила и окна группируются по исполнителю, занятость сохраняет пересечения других локаций. Факты получены до преобразования. Блокировки ресурса, расчёт слотов, прямой путь при остановке очереди и инвалидация spans вместе с old_spans остаются у владельца. Пакеты по 100 источников и 2000 целей обрабатываются в памяти.
