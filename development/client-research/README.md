# База знаний о клиентской записи

[CRM и приложения студий](products.md) · [12 визуальных референсов](visual.md) · [Обзор компонентов онлайн-записи](../../reports/Компоненты%20онлайн%20записи.md)

Материалы помогают проследить путь от настройки в кабинете до действия клиента. Для требований Ritmica см. [спецификацию конструктора записи](../../docs/public-booking-builder-spec.md). Поведение других продуктов само по себе не задаёт требований.

## С чего начать

| Задача | YCLIENTS и YPLACES | vivaCRM |
| --- | --- | --- |
| Выбрать первый шаг формы | [Три варианта навигации](../../research_notes/Компоненты%20онлайн%20записи/YCLIENTS.md) | [Мини-сайт с виджетами](../vivacrm/Документация/Статьи/1796903270-vidzhet-mini-sayt-s-vidzhetami.html) |
| Найти свободное время | [Расписание и ресурсы](../yclients/knowledge-base/cabinet-and-booking.md) | [От смены до записи](../vivacrm/Документация/README.md) |
| Забронировать место в группе | [Клиентская форма](../../research_notes/Компоненты%20онлайн%20записи/YCLIENTS.md) | [Групповые записи](../vivacrm/Документация/Статьи/1796903533-vidzhet-gruppovye-zapisi.html) |
| Вернуться после записи | [Клиентское приложение YPLACES](../landing/yplaces/README.md) | [Личный кабинет](../vivacrm/Документация/Статьи/1796903193-vidzhet-lichnyy-kabinet.html) |
| Настроить услуги и оформление | [Пример выбора цвета](../yclients/knowledge-base/example-color-picker.md) | [Экран услуг приложения](../vivacrm/Документация/Статьи/1796903305-vidzhet-uslugi-v-mobilnom-prilozhenii.html) |
| Найти скриншоты кабинета | [Атлас](../yclients/Атлас%20YCLIENTS.html) | [Экраны по разделам](../vivacrm/README.md) |

## Сопоставление с аудитом Ritmica

| Что сравнить | Другие продукты | Наблюдения в Ritmica |
|---|---|---|
| Выбор дня и свободного времени | [Расписание YCLIENTS](../yclients/knowledge-base/cabinet-and-booking.md) | [Клавиатура и календарь](../harnexus-audit/stage-06.md#u02) · [Замеры смены даты](../harnexus-audit/stage-10.md) |
| Стоимость, предоплата и отмена | [CRM и приложения студий](products.md) | [Подтверждение записи и оплаты](../harnexus-audit/stage-07.md) · [Статус после отмены](../harnexus-audit/stage-08.md) |
| Интерфейс записи | [Визуальные референсы](visual.md) | [Предложения и критерии UI/UX](../harnexus-audit/ui-ux.md) · [Очередь исправлений](../harnexus-audit/backlog.md) |

[Итоги всех 13 этапов](../harnexus-audit/summary.md) · [Сценарии и доказательства](../harnexus-audit/coverage.md) · [Открытые проверки](../harnexus-audit/stage-13.md)

## Приложения и разработка

- [Обзор продуктов](products.md) объединяет YCLIENTS, vivaCRM, PilatesMania на FitBase и SMSTRETCHING. В нём собраны ссылки на магазины, правила отмены, сведения об эмуляторе и сценарии проверки.
- [REST API YCLIENTS](../yclients/knowledge-base/rest-api.md) · [Swagger FitBase](https://api.fitbase.io/docs_v2) · [Локальная справка vivaCRM](../vivacrm/Документация/Оглавление.md).
- [Сеть и филиалы](../../reports/Сеть%20и%20филиалы%20Ritmica.md) — отдельное исследование для сценариев с несколькими адресами.

При пополнении базы указывать источник и дату, различать описание поставщика, проверенное поведение конкретной студии и предложение для Ritmica. Существующие архивы и снимки интерфейсов оставлять в исходных папках.
