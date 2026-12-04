# Модули Ritmica

Ritmica — приложение Elixir/Phoenix. При изменении бизнес-правила начните с публичного контекста в `lib/ritmica/`. HTTP-маршруты и контроллеры находятся в [RitmicaWeb](../../lib/ritmica_web/router.ex).

| Область | Модули и ответственность |
| --- | --- |
| Аккаунты и права | [Identity](../../lib/ritmica/identity.ex) — аккаунты и роли. [Access](../../lib/ritmica/access.ex) — проверка полномочий и области доступа. [Audit](../../lib/ritmica/audit.ex) — журнал действий. |
| Организации и услуги | [Organizations](../../lib/ritmica/organizations.ex) — организации, филиалы и их настройки. [Blocks](../../lib/ritmica/blocks.ex) — доступность функциональных блоков. [Catalog](../../lib/ritmica/catalog.ex) — услуги, их доступность по филиалам и цены исполнителей. |
| Расписание и визиты | [Scheduling](../../lib/ritmica/scheduling.ex) — графики, групповые занятия и доступность. [Bookings](../../lib/ritmica/bookings.ex) — создание и переходы состояний записей. [ShiftCancellations](../../lib/ritmica/shift_cancellations.ex) — массовая отмена рабочего дня сотрудника. |
| Публичная запись | [Publication](../../lib/ritmica/publication.ex) — версии форм и шаблонов. [PublicBooking](../../lib/ritmica/public_booking.ex) — запись из опубликованной формы через общий механизм бронирования. [ClientLogin](../../lib/ritmica/client_login.ex) — попытки входа и подтверждение контакта в публичной форме. |
| Клиенты и коммуникации | [Customers](../../lib/ritmica/customers.ex) — карточки клиентов организации и их привязка к аккаунтам. [Notes](../../lib/ritmica/notes.ex) — заметки с правами объекта. [Notifications](../../lib/ritmica/notifications.ex) — намерения доставки и повторы. [Waitlist](../../lib/ritmica/waitlist.ex) — лист ожидания и приглашения на свободные слоты. |
| Календари и публикация слотов | [CalendarFeed](../../lib/ritmica/calendar_feed.ex) — персональная отзываемая iCalendar-лента сотрудника. [SlotPost](../../lib/ritmica/slot_post.ex) — SVG и текст для публикации выбранных свободных слотов. |
| Оплата и остатки | [Payments](../../lib/ritmica/payments.ex) — настройки продавца, оплата, распределение сумм и кассовый журнал. [Refunds](../../lib/ritmica/payments/refunds.ex) — возвраты и перенос оплаты. [Fiscal](../../lib/ritmica/payments/fiscal.ex) — фискальные операции. [Passes](../../lib/ritmica/passes.ex) и [Certificates](../../lib/ritmica/certificates.ex) — абонементы, сертификаты и их остатки. |
| CRM и продвижение | [CRM](../../lib/ritmica/crm.ex) — классификация клиентов, сегменты и лояльность. [Campaigns](../../lib/ritmica/campaigns.ex) — аудитории рассылок и состояние доставки. [Analytics](../../lib/ritmica/analytics.ex) — атрибуция, конверсии Метрики и расходы Директа. |
| Отчётность и эксплуатация | [Reports](../../lib/ritmica/reports.ex) — визиты, выручка и загрузка. [Payroll](../../lib/ritmica/payroll.ex) — расчётные записи о вознаграждении. [DataExchange](../../lib/ritmica/data_exchange.ex) — импорт и выгрузка XLSX. [Operations](../../lib/ritmica/operations.ex) — диагностика релиза. |

Публичная форма и рабочий журнал используют общий механизм записи. Правила визита ищите в `Bookings`, доступность времени и мест — в `Scheduling`, а денежные операции — в `Payments`. Внешние протоколы и шаги проверки описаны в [справочнике интеграций](../integrations/README.md).
