# Клиентская запись в CRM и приложениях студий

[К базе знаний](README.md) · [Визуальные референсы](visual.md)

Обзор открытых источников от 14 декабря 2026 года. Цель — сравнить клиентский путь для Ritmica. Версии ниже относятся к карточкам RuStore. Приложения не запускались, доступ к закрытым кабинетам не проверялся.

## Связи между продуктами

- [Pilates Mania](https://pilatesmania.ru/) ведёт на приложение FitBase. Функции платформы могут быть отключены у конкретной студии.
- [Архивная вакансия SMSTRETCHING от 20 февраля 2025 года](https://dreamjob.ru/employers/139408/vakansii/117518319) связывает создание vivaCRM с основателем сети Николаем Кондратюком и его командой. Текущий состав серверной и мобильной частей из этого установить нельзя.

## YCLIENTS и YPLACES

[Локальная база знаний](../yclients/knowledge-base/README.md) · [Справка](https://support.yclients.ru/) · [Документация API](https://developers.yclients.ru/ru/). Локальный срез от 3 декабря 2026 года.

- [Индивидуальная и групповая запись глазами клиента](../../research_notes/Компоненты%20онлайн%20записи/YCLIENTS.md). В меню клиент сам выбирает первый шаг, пошаговая форма задаёт последовательность, короткая открывает конкретный шаг. Для Ritmica стоит проверить переход со страницы тренера сразу к его свободному времени.
- [График, ресурсы и онлайн-запись](../yclients/knowledge-base/cabinet-and-booking.md). У группового события есть вместимость, у брони — число занятых мест. При сравнении проверить, что видит второй клиент, когда первый забирает последнее место.
- [Атлас кабинета](../yclients/Атлас%20YCLIENTS.html) и [карта разделов](../yclients/Карта%20YCLIENTS.md) помогают найти настройку со стороны администратора. [Галерея YPLACES](../landing/yplaces/README.md) показывает, как те же возможности объясняют клиенту.
- [Разбор REST API](../yclients/knowledge-base/rest-api.md) и [индекс 304 операций](../yclients/knowledge-base/rest-api-index.json). При проектировании разделять публичный выбор времени и операции сотрудника в журнале. [Расширения и события](../yclients/knowledge-base/plugins.md) описывают точки встраивания.
- [Сеть, платежи и уведомления](../yclients/knowledge-base/operations-and-network.md) · [Предложения для Ritmica](../yclients/knowledge-base/ritmica-design-notes.md) · [Каталог источников](../yclients/knowledge-base/source-index.md).

## vivaCRM — как студия собирает клиентский интерфейс

- [Обзор виджетов и встраивание](https://help.vivacrm.ru/hc/userhelp/articles/1796903116-vidzhety-vivacrm-kakie-byvayut-kak-sozdat-i-razmestit-na-sayte). Сравнить встроенный блок и открытие по кнопке.
- [Групповые занятия](https://help.vivacrm.ru/hc/userhelp/articles/1796903533-vidzhet-gruppovye-zapisi). День, неделя, месяц, период доступности записи, фильтры по локации, исполнителю, времени и направлению.
- [Персональная запись](https://help.vivacrm.ru/hc/userhelp/articles/1796903138-vidzhet-personalnaya-zapis) и [каталог абонементов](https://help.vivacrm.ru/hc/userhelp/articles/1796903170-vidzhet-katalog-abonementov). Сравнить выбор слота и покупку пакета.
- [Личный кабинет](https://help.vivacrm.ru/hc/userhelp/articles/1796903193-vidzhet-lichnyy-kabinet). Отдельные QR-коды клиента и записи, возврат исходным способом или в виде предоплаченной услуги, сертификаты и плитки других виджетов.
- [Услуги в приложении](https://help.vivacrm.ru/hc/userhelp/articles/1796903305-vidzhet-uslugi-v-mobilnom-prilozhenii). Администратор задаёт набор и порядок пунктов из существующих виджетов. В статье есть скриншоты.
- [Вебхуки дополнительных услуг](https://help.vivacrm.ru/hc/userhelp/articles/1795522341-vebkhuki-po-dop-uslugam-kak-vneshnemu-servisu-poluchat-zapisi) и [аналитика виджетов](https://help.vivacrm.ru/hc/userhelp/articles/1783535411-analitika-vidzhetov-vivacrm-utm-metki-roistat-yandeks-metrika-i-vk-reklama). Общедоступную полную спецификацию API и единое клиентское приложение под названием vivaCRM подтвердить не удалось.

В репозитории есть [снимки кабинета](../vivacrm/README.md), [разбор доступности по сменам](../vivacrm/Документация/README.md) и [оглавление локальной справки](../vivacrm/Документация/Оглавление.md).


## PilatesMania и FitBase

- [RuStore](https://www.rustore.ru/catalog/app/io.fitbase.ajfivetwoninethreetwo) · [App Store](https://apps.apple.com/ru/app/pilatesmania/id6751711679). Android `io.fitbase.ajfivetwoninethreetwo`, версия 2000.16.175 от 27 августа 2026, Android 7+. В описании есть расписание, групповая запись, напоминание за три часа и срок действия услуг.
- [Правила студии](https://pilatesmania.ru/) предусматривают отмену через кабинет не позднее чем за 12 часов. Сравнить персональную и групповую запись.
- [Настройка главного экрана, меню и магазина](https://help.fitbase.io/a/app-settings) · [настройки бронирования](https://help.fitbase.io/a/schedule-booking-settings) · [статусы записи](https://help.fitbase.io/a/schedule-statuses) · [обновление приложения с примерами](https://fitbase.io/blog/mobileupdate/15122022).
- [FitBase API v2 в Swagger](https://api.fitbase.io/docs_v2) · [официальная инструкция](https://help.fitbase.io/a/integrations-api). Для запросов нужен разрешённый доступ к своей организации и выбранным филиалам. Документация интеграции не устанавливает, как устроен внутренний API приложения.

## SMSTRETCHING — запись в студии

- [Google Play](https://play.google.com/store/apps/details?id=ru.smstretching.appstudio) · [RuStore](https://www.rustore.ru/catalog/app/ru.smstretching.appstudio) · [история обновлений iOS](https://apps.apple.com/ru/app/id1392690370). Android `ru.smstretching.appstudio`, в RuStore 16.16.3 от 12 марта 2025. У iOS упоминаются лист ожидания на главном экране, выбор места на FitBoxing и добавление в календарь. Проверить совпадение с Android.
- [Расписание](https://smstretching.ru/timetable/) · [Цены](https://smstretching.ru/price/) · [Профиль](https://smstretching.ru/profile/) · [Подарочная карта](https://smstretching.ru/egift/). [Онлайн-тренировки](https://smstretching.live/) выделены отдельно.
- [Оферта, п. 4.8](https://smstretching.ru/public-offer/). Для сохранения оплаты отмена или перенос возможны минимум за 12 часов. При более поздней отмене занятие списывается.

## Как сравнить на Android

[Android Studio Device Manager](https://developer.android.com/studio/run/managing-avds) позволяет создать виртуальный телефон с Google Play. Для второго магазина доступен [официальный APK самого RuStore](https://www.rustore.ru/instruction) и [инструкция установки приложений](https://www.rustore.ru/help/users/app-management/app-from-rustore). Совместимость с конкретным эмулятором не проверена. Прямых APK от издателей студий не найдено.

## Чек-лист для Ritmica

Для каждого шага фиксировать платформу, версию, экран, число действий, текст ошибки и способ вернуться к выбору. Для проверки платных сценариев использовать только собственную тестовую среду или демо с разрешением.
1. Гость выбирает город, студию, направление и дату. В какой момент требуется телефон? Сохраняются ли фильтры после входа?
2. Занятие заполнено. Где виден лист ожидания, как узнать об освободившемся месте и сколько действует предложение?
3. Абонемент не подходит или истекает до занятия. Объясняет ли система причину и возвращает ли к выбранному занятию после покупки?
4. Отмена за 12 часов 1 минуту, ровно за 12 часов и за 11 часов 59 минут. До подтверждения должны быть понятны последствия для остатка занятий и оплаты.
5. После бронирования найти ближайшее занятие, адрес, тренера, QR-код и добавление в календарь. После отмены сверить остаток и статус записи.
6. Сравнить сайт и приложение при смене филиала, пустом расписании и повторном открытии профиля.

## Границы поиска

В индексируемых результатах GitHub по названиям, доменам проектов и FitBase не найдено подтверждённых официальных репозиториев клиентских приложений или их SDK. Публичность всего исходного кода, фреймворки и внутренние протоколы не установлены.
