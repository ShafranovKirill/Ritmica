# Google Calendar, Apple Calendar и iCalendar

[Подключить Apple Calendar](apple-calendar/README.md) · [Подключить Google Calendar](google-calendar/README.md)

| Сценарий | Состояние | Как работает |
| --- | --- | --- |
| Рабочее расписание сотрудника | Бэкенд реализован | [CalendarFeed](../../lib/ritmica/calendar_feed.ex) выдаёт персональную отзываемую ссылку `/calendar/<token>.ics`. Apple и Google читают ленту. |
| Добавление отдельного визита клиентом | Предусмотрено для интерфейса | Кнопка открывает заполненное событие в Google или отдаёт файл `.ics`. Сохранённое событие может остаться прежним после переноса или отмены. |
| Блокировка слотов по личному Google Calendar | Отложено | Сотрудник подключает Google через OAuth и выбирает календари. Google FreeBusy возвращает интервалы занятости. Для изменений рабочих событий через API потребуется отдельное согласие и сценарий. |
| Чтение личной занятости из iCloud | Отложено | Требуется отдельное решение о способе подключения. |

## Подписка в Apple и Google

- **Apple.** В «Календаре» добавьте календарь по подписке и вставьте URL ленты. Если выбрать iCloud, подписка доступна на устройствах этой учётной записи. [Подписки iCloud](https://support.apple.com/en-ie/102301)
- **Google.** На компьютере откройте «Другие календари», выберите добавление по URL и вставьте ссылку. После подключения проверьте видимость в приложении. [Подписка по URL](https://support.google.com/calendar/answer/37100?hl=en)
- **Контракт ленты.** Формат iCalendar, тип `text/calendar`, один `VEVENT` на индивидуальный визит или на целое групповое занятие. [Область доступа](../../lib/ritmica/scheduling/calendar_events.ex) может включать разрешённые события коллег. После переноса сохраняется `UID`, после отмены событие удаляется из ленты. Состав событий ограничен рабочими визитами, доступными сотруднику. Ссылка даёт доступ к его ленте, поэтому её следует хранить как секрет. Клиенты календарей обновляют подписку по собственному расписанию. [Стандарт RFC 5545](https://www.rfc-editor.org/rfc/rfc5545) · [Результат этапа 3](../../development/backend-stages/03-result.md)

## Справочник Google Calendar API

[Локальный снимок выбранных методов Discovery](reference/google-calendar-discovery-excerpt.json) содержит адреса, HTTP-методы, разрешения и поля FreeBusy. Снимок получен 4 декабря 2026 года.

| Задача | Контракт |
| --- | --- |
| Читать интервалы занятости | `POST /freeBusy`, в запросе `timeMin`, `timeMax` и `items[].id`. Для чтения запросите у пользователя подходящее разрешение, например `calendar.events.freebusy`, и используйте ID выбранных календарей. В ответе — интервалы `calendars[id].busy[]` и ошибки отдельных календарей. [FreeBusy](https://developers.google.com/workspace/calendar/api/v3/reference/freebusy/query) |
| Завести отдельный рабочий календарь | `POST /calendars`. Для календаря, созданного приложением, проверьте область `calendar.app.created`. [Создание календаря](https://developers.google.com/workspace/calendar/api/v3/reference/calendars/insert) · [Области доступа](https://developers.google.com/workspace/calendar/api/auth) |
| Вести рабочие события в Google | Создание, обновление и удаление через ресурс `events`. При интеграции потребуется хранить ID календаря и события для повторных запросов и переносов. [Calendar Events API](https://developers.google.com/workspace/calendar/api/v3/reference/events) |

Для живой проверки откройте одну тестовую ленту в Apple и Google, затем проверьте создание, перенос, отмену и отзыв ссылки. Сравнение продуктов и сценариев хранится в [материалах исследования](../../development/technical-research/calendar-research.md).
