# Плагины YCLIENTS

Проверено 3 декабря 2026 года. В документе сопоставлены публичная справка, отдельные протоколы партнёрских расширений и содержимое демонстрационного репозитория. Доступность в конкретном филиале и версии интерфейса требует отдельной проверки. Для практического разбора см. [пример выбора цвета и четыре демопакета](example-color-picker.md).

## Три интерфейса интеграции

| Интерфейс | Где работает | Как общается с платформой | Для чего полезен как ориентир |
| --- | --- | --- | --- |
| Нативный Frontend-плагин | ERP или клиентский виджет | Хост загружает пакет согласно манифесту. Коммуникация через события документа и ограниченные возможности конкретного хоста | Настройки, элементы в заранее выбранных зонах, оформление клиентской записи. [Понятия и статусы](https://support.yclients.ru/67-833-834-837--osnovnye-koncepty-i-terminologiya/) |
| Виджет расширения в отдельном фрейме | Точки ERP для чата, задачника и вкладок сущностей | Параметры при открытии, `postMessage`, специализированные серверные уведомления | Встраивание интерфейса уже существующей системы партнёра. [Техническое руководство по расширениям](https://support.yclients.ru/67-767-771--tehnicheskaya-dokumentaciya-po-integracii-rasshirenij-vnutri-yclients/) |
| Интеграция или Backend-плагин | Сервер партнёра или выделенная среда плагина | Публичный REST API, уведомления о событиях, протокол подключения приложения. У серверного плагина есть собственная инфраструктурная конфигурация | Синхронизация данных, задачи вне UI и интеграции. [Обзор](https://support.yclients.ru/67-833-834-837--osnovnye-koncepty-i-terminologiya/) · [Backend-плагин](https://support.yclients.ru/67-833-836-901--sozdanie-backend-plagina/) |

В обзорной статье запланированные возможности отмечены ⏳. Наличие схемы, имени события или кода в примере само по себе не устанавливает доступность функции в рабочем ERP и для конкретного партнёра. [Основные понятия](https://support.yclients.ru/67-833-834-837--osnovnye-koncepty-i-terminologiya/) · [Каталог ERP-зон](https://support.yclients.ru/67-833-835-845-947--zony-vstraivaniya-plaginov-erp/)

## Контракт загрузки и жизненный цикл

- Общий `contract.json` содержит идентификатор плагина `plugin-slug` и словарь `packages`. Запись пакета задаёт `application` со значением `erp` или `widget` и массив `areas`. Руководство описывает SemVer-поле `version`, а коммит деморепозитория его не содержит. При создании реального пакета следует сверять требования площадки для своего процесса публикации. [Контракт](https://support.yclients.ru/67-833-835-840-911--struktura-i-nastrojka-contract-json/) · [Демоконтракт](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/contract.json)
- Хост предоставляет размеченный контейнер и начальный контекст. Пакет либо монтирует экран в контейнер, либо передаёт конфигурацию. Общий конверт включает логическую зону `area`, экземпляр `containerId` и данные `payload`. В многократной зоне, например карточках визитов, экземпляр нужен для адресного ответа. [Зоны](https://support.yclients.ru/67-833-835-840-910--zony-vstraivaniya-plaginov/) · [Обмен хоста с плагином](https://support.yclients.ru/67-833-835-841-912--kommunikaciya-mezhdu-host-prilozheniem-i-plaginom/)
- Транспорт этого протокола — `CustomEvent` на `document`. `EventEmitter` используется как локальная событийная абстракция, `DocumentEventEmitter` связывает её с документом; эти события не переходят автоматически в iframe. При размонтировании обработчики снимаются. Имя события помогает маршрутизации, а серверные права по-прежнему нужно проверять отдельно. [EventEmitter](https://support.yclients.ru/67-833-835-841-914--eventemitter/) · [DocumentEventEmitter](https://support.yclients.ru/67-833-835-841-915--documenteventemitter/)
- Жизненный цикл партнёра состоит из учётной записи разработчика, карточки приложения, согласования условий и рабочего доступа, разработки и теста, проверки, публикации и поддержки версий. Инструкции описывают GitLab, доступ команды к инфраструктуре и CI после согласования. Шаблон можно изучать публично, но публикация требует отдельного партнёрского процесса. [Жизненный цикл](https://support.yclients.ru/67-833-834-838--zhiznennyj-cikl-plagina/) · [Модерация приложения](https://support.yclients.ru/67-68-207--moderaciya-prilozheniya/)

### Направления событий и обратных вызовов

| Кто отправляет | Имя / форма | Назначение и границы подтверждения |
| --- | --- | --- |
| Хост → пакет | `host:{area}:ready` | Начать работу; есть отдельные задокументированные события для ERP и `host:root:ready` при инициализации виджета |
| Хост → пакет | `host:{area}:update` | Передать изменившийся контекст, чтобы пакет пересчитал состояние; описано в общем протоколе |
| Пакет → хост | `plugin:{containerId}:ready` | Подтвердить монтирование или вернуть конфигурацию конкретного контейнера |
| Пакет → хост | `plugin:{containerId}:shutdown` | Сообщить о завершении или ошибке в рамках описанного протокола |
| Утилиты демо, оба направления | Суффиксы `ready`, `update`, `shutdown` | Генераторы поддерживают три суффикса в обеих группах; это шире наблюдаемого набора событий, поэтому для каждой зоны нужен её список |
| Widget API → обработчик партнёра | `clickAction: () => void` | Callback в описании кнопки слота и кнопки модального окна |
| Редактор → iframe-превью в демо | `MessageEvent` типа `color_tokens_map` | Канал превью, отдельный от событий документа и от публичного REST API |

В общей статье ответы плагина именуются по зоне, а инструкция о контейнерах уточняет `containerId`. В исходнике редактора цвета ответ формируется из идентификатора контейнера, а локальный тестовый хост подписывается с идентификатором зоны. Это расхождение следует проверить в тестовой среде перед совместимой реализацией. [Обмен сообщениями](https://support.yclients.ru/67-833-835-841-912--kommunikaciya-mezhdu-host-prilozheniem-i-plaginom/) · [Контейнеры](https://support.yclients.ru/67-833-835-840-910--zony-vstraivaniya-plaginov/) · [Конкретные события](https://support.yclients.ru/67-833-835-841-913--spisok-vozmozhnyh-sobytij/) · [Генераторы событий в демо](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/packages/utils/src/core/events.ts) · [Описание кнопок](https://support.yclients.ru/67-833-835-899-920-921-925--twapislotcomponentinfo/)

## Где может появиться расширение

### ERP

| Идентификатор | Место и операция |
| --- | --- |
| `erp-visit-modal-client-card-sidebar` | Добавление в правую колонку клиента в визите |
| `erp-visit-modal-client-card-info` | Добавление в левую информационную колонку |
| `erp-visit-modal-client-details` | Добавление в основную область подробностей о клиенте |
| `erp-timetable-record-client-name` | Замена текста имени в отдельной записи на сетке журнала |
| `erp-timetable-controls-goods-sale` | Запланированное добавление рядом с продажей товаров |
| `nav-menu-item` | Запланированное добавление пункта в основное меню |
| `plugin-settings` | Настройки расширения в ERP, пример редактора цвета |

Примеры `ready` для продажи и меню включены в справочник событий, а ERP-таблица помечает эти зоны запланированными. Событие для подробностей клиента в примере содержит `card-details` в имени и `client-details` в контексте, поэтому варианты нельзя считать взаимозаменяемыми без проверки. [ERP-зоны](https://support.yclients.ru/67-833-835-845-947--zony-vstraivaniya-plaginov-erp/) · [Матрица событий](https://support.yclients.ru/67-833-835-841-913--spisok-vozmozhnyh-sobytij/) · [Демоконтракт](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/contract.json)

### Клиентская онлайн-запись

`root` — точка инициализации пакета. Внутри страницы вызов Widget API выбирает конкретный слот. Слоты с `prepend` располагаются перед нативным содержимым, слоты с `last` — в конце списка. [События](https://support.yclients.ru/67-833-835-841-913--spisok-vozmozhnyh-sobytij/) · [Все слоты виджета](https://support.yclients.ru/67-833-835-899-943--zony-vstraivaniya-plaginov-vidzheta/)

| Слот | Где и с каким контекстом |
| --- | --- |
| `staff_info_comments` | Дополнение карточки мастера, `masterId` |
| `record_type_prepend`, `record_type_last` | Перед и после вариантов индивидуальной/групповой записи |
| `menu_prepend`, `menu_last` | Перед и после пунктов меню индивидуальной записи |
| `master_select_prepend` | Перед списком специалистов |
| `services_select_prepend` | Перед выбором услуг |
| `activity_select_prepend` | Перед выбором группового занятия |
| `master_tag` | Метка конкретного мастера, `masterId` |
| `service_tag` | Метка конкретной услуги, `serviceId` |

Тип контейнера определяет необходимость передать идентификатор мастера либо услуги. Перечень слотов и таблица типов контекста доступны отдельно. [Слоты виджета](https://support.yclients.ru/67-833-835-899-943--zony-vstraivaniya-plaginov-vidzheta/) · [Контекст контейнера](https://support.yclients.ru/67-833-835-899-920-921-923--twapislotcontainerinfo/)

### Widget API

| Вызов | Данные | Кратность и эффект |
| --- | --- | --- |
| `setColorTokens` | Неполный набор разрешённых токенов, значения HEX | Однократный вызов по классификации публичного SDK. Меняет основную палитру. [Источник](https://support.yclients.ru/67-833-835-899-920-935-939--setcolortokens/) |
| `addSlotInfo` | Информация о контейнере и типе элемента, опционально уже выданный ID | Повторяющийся вызов. Возвращённый ID поддерживает обновление ранее добавленного элемента. [Источник](https://support.yclients.ru/67-833-835-899-920-935-938--addslotinfo/) |
| `openModalWindow` | Заголовок, тело и кнопки с обработчиками | Повторяющийся вызов для открытия окна. [Источник](https://support.yclients.ru/67-833-835-899-920-935-937--openmodalwindow/) |
| `closeModalWindow` | Без параметров | Повторяющийся вызов для закрытия открытого окна. [Источник](https://support.yclients.ru/67-833-835-899-920-935-936--closemodalwindow/) |
| `addRedirectAfterOrderCreation` | URL и необязательное ограничение на предоплаченные записи | Однократная настройка перехода после создания записи. [Источник](https://support.yclients.ru/67-833-835-899-920-935-940--addredirectafterordercreation/) |

Типы вставок различают кнопку, ссылку, HTML и пустой элемент. У кнопок есть варианты оформления и callback, у ссылки — текст, стиль и URL, у модального окна — свои кнопки. Для собственного публичного API «Ritmica» стоит проверить, достаточно ли типизированных кнопок и ссылок. Поддержка произвольного HTML увеличивает поверхность, которую нужно контролировать. [Типы вставок](https://support.yclients.ru/67-833-835-899-920-921-925--twapislotcomponentinfo/) · [Тип модального окна](https://support.yclients.ru/67-833-835-899-920-921-926--twapimodalinfo/) · [Кнопка + модальное окно](https://support.yclients.ru/67-833-835-899-920-941-942--knopka-modalka/)

## Сборка, тестовые режимы и диагностика

- В руководстве для Frontend-плагина перечислены JS/TS, React 18+ и Vue 3+, Node ≥18, npm ≥9, Vite ≥5 и выход ESM. `apps/` содержит пакеты, `packages/` — общие библиотеки, `tools/` — сборку. В опубликованной документации Vite-конфигурации указан другой минимальный Node для пакета, чем в требованиях к целому плагину. При использовании шаблона ориентиром служат требования к целому плагину и его CI. [Требования](https://support.yclients.ru/67-833-835-970--trebovaniya-k-frontend-plaginu/) · [Структура](https://support.yclients.ru/67-833-835-839-907--struktura-repozitoriya-plagina/) · [Vite](https://support.yclients.ru/67-833-835-842-917--paket-konfiguracij-sborki-vite/)
- Сборка даёт отдельные файлы JS/CSS, манифест пакета, при соответствующей настройке карту исходников. Статья об общей сборке иллюстрирует манифест через `name/files`. Валидатор ожидает другой формат: ключ имени пакета и записи `name/type`, где тип — `script` или `stylesheet`. Генератор в публичном репозитории ближе к формату валидатора: перечисляет JS-точки входа и CSS, без карт исходников в манифесте. Проверять нужно артефакт и версию принимающей инфраструктуры. [Сборка](https://support.yclients.ru/67-833-835-842-916--sborka-paketa-plagina/) · [Валидатор](https://support.yclients.ru/67-833-835-842-976--skript-validacii-artefaktov-sborki/) · [Генератор в исходниках](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/tools/vite/src/plugins/manifest.ts)
- Для ERP описан тестовый загрузчик JS/CSS из размещённой сборки, список подключений и расширенные логи. Для виджета — загрузчик локального JS, сигнал `host:root:ready` и режим `mocked=true` с подготовленными данными. Режимы разработки полезны как отдельная площадка для проверки темы и слотов. В рабочую систему примеры не устанавливали. [ERP-тест](https://support.yclients.ru/67-833-835-845-948--testirovanie-plagina-erp/) · [Размещение артефактов](https://support.yclients.ru/67-833-835-845-949--razmeshenie-js-css-fajlov-plagina-dlya-testirovaniya/) · [Тест виджета](https://support.yclients.ru/67-833-835-899-919--testirovanie-plagina-vidzheta/)
- Деморепозиторий содержит общий TS HTTP-клиент с Fetch, перехватчиками запросов/ответов, отменой, таймаутом и настройкой повторов. В документации Axios обозначен как будущая реализация. Идеи полезны для клиента интеграции, а повтор изменяющих запросов у «Ritmica» зависит от идемпотентности операции. [HTTP-клиент](https://support.yclients.ru/67-833-835-843--http-klient-dlya-raboty-s-api-yclients/) · [Исходники клиента](https://github.com/yclients/example-plugin-frontend/tree/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/packages/api)

## Backend-плагин, партнёрские callbacks и фреймы

**Backend-плагин.** YCLIENTS описывает контейнерную среду с параметрами API, базы, кеша и брокера через окружение. Языки не ограничены PHP при соблюдении протоколов, хотя готовый SDK ориентирован на PHP и адаптеры Symfony/Laravel. В одном документе параметр БД описан как PostgreSQL DSN, а учебный локальный Compose показывает MySQL. Набор инфраструктуры уточняется у команды площадки. Логирование и сетевые таймауты в руководстве — требования к разработке плагина. [Создание Backend-плагина](https://support.yclients.ru/67-833-836-901--sozdanie-backend-plagina/) · [Подключение окружения](https://support.yclients.ru/67-833-836-888--podklyuchenie-trebuemyh-servisov/) · [Docker-пример](https://support.yclients.ru/67-833-836-891--struktura-proekta-plagina-docker/) · [PHP SDK](https://support.yclients.ru/67-833-836-886--sdk-plugin-bundle/) · [Безопасность и эксплуатация](https://support.yclients.ru/67-833-836-887--rukovodstvo-po-razrabotke-i-bezopasnosti-plaginov/)

**Подключение интеграции.** Регистрационная ссылка ведёт на внешний сервис через переход или вкладку с iframe. Справка описывает опциональную передачу `user_data` и массовый выбор филиалов с экраном прав. Base64 в описании относится к кодированию, для собственных интеграций компании и права стоит проверять сервером. [Передача данных при подключении](https://support.yclients.ru/67-69-212--peredacha-dannyh-polzovatelej-pri-podklyuchenii-integracii/) · [Регистрация во фрейме](https://support.yclients.ru/67-69-213--kak-nastroit-registraciyu-cherez-iframe/) · [Несколько филиалов](https://support.yclients.ru/67-69-215--kak-nastroit-podklyuchenie-integracii-v-neskolkih-filialah/)

**Оплата подписки приложения.** Уведомление об успешном платеже идёт на указанный `Callback URL`. В контракте есть филиал, приложение, идентификатор платежа, сумма, валюта, скидка и период подписки. Статья описывает отдельный HMAC-SHA256 формат подписи выбранных полей. Он относится к этому уведомлению, а не ко всем webhook-уведомлениям REST. [Успешная оплата подписки](https://support.yclients.ru/67-70-219--peredacha-informacii-ob-uspeshnoj-oplate-podpiski-na-storone-yclients/) · [Webhook-события](https://support.yclients.ru/67-69-993--webhooks-v-yclients/)

**Фреймы расширений.** Вкладки сотрудника, визита и клиента получают идентификаторы и тип сущности, отдают `iframe_ready` и могут запросить контекст через `iframe_request_entity`. Хост отвечает `yclients_response_entity`. Вкладка монтируется при открытии, фрейм удаляется при переключении. Чат описывает отдельные сигналы `phone_change`, `load_client` и серверное уведомление о входящем сообщении. Задачник/лист ожидания — отдельная интеграционная поверхность. [Вкладки сущностей](https://support.yclients.ru/67-767-771-774--vkladki-v-razdelah-sotrudniki-o-kliente-v-okne-zapisi-o-vizite-v-okne-zapisi/) · [Чат](https://support.yclients.ru/67-767-771-773--chat-v-okne-vizita-i-zhurnale-zapisi/) · [Задачник](https://support.yclients.ru/67-767-771-772--list-ozhidaniya-zadachnik/)

### Сверка партнёрских интерфейсов

| Переход | Данные и обязательство стороны |
| --- | --- |
| Согласие в карточке приложения → страница интегратора | Для одного филиала поступает `salon_id`, для нескольких — массив `salon_ids[]`. После входа или регистрации интегратор вызывает активацию. В справке указано окно в один час после согласия, а для массового подключения активацию нужно выполнить по всем выбранным филиалам. Вариант с iframe сохраняет этот протокол. [Подключение](https://support.yclients.ru/67-68-191--podklyuchenie-integracii-cherez-marketplejs/) · [Несколько филиалов](https://support.yclients.ru/67-69-215--kak-nastroit-podklyuchenie-integracii-v-neskolkih-filialah/) · [Операция API](https://developers.yclients.ru/ru/#operation/marketplace.notifications.callback_with_settings) |
| Опциональные данные при первом подключении | При включённой настройке к URL добавляются `user_data` и `user_data_sign`. JSON передаётся как Base64; подпись HMAC-SHA256 в примере считается по декодированной строке JSON с ключом партнёра. Это отдельный формат от уведомлений об оплате. [Протокол передачи](https://support.yclients.ru/67-69-212--peredacha-dannyh-polzovatelej-pri-podklyuchenii-integracii/) |
| Открытие вкладки сотрудника, визита или клиента | Именованные параметры `salon_id`, `user_id`, `entity_id` и `entity_type`. Готовность в сообщении содержит логическое `success`. Ответ на запрос сущности содержит `entity_type` и `entity`. Визит может быть без клиента. Описание отдельно различает доступность окон записи 2.0 и старого окна. [Протокол вкладок](https://support.yclients.ru/67-767-771-774--vkladki-v-razdelah-sotrudniki-o-kliente-v-okne-zapisi-o-vizite-v-okne-zapisi/) |
| Компоновка и вес iframe | В руководстве для панели журнала указаны ширина 374 px и условие скрытия при разрешении ниже 1100 px. Статьи требуют суммарно менее 700 КБ JS/CSS и разных пределов на файл — 150 КБ для чата, 300 КБ для вкладок и задачника. У вкладочных расширений нужно предусмотреть работу при ограниченном браузерном хранилище. Эти значения относятся к конкретным расширениям YCLIENTS. [Требования к панели](https://support.yclients.ru/67-767-770--chto-nuzhno-sdelat-partneru-chtoby-vidzhet-rasshireniya-poyavilsya-u-klientov/) · [Чат](https://support.yclients.ru/67-767-771-773--chat-v-okne-vizita-i-zhurnale-zapisi/) · [Вкладки](https://support.yclients.ru/67-767-771-774--vkladki-v-razdelah-sotrudniki-o-kliente-v-okne-zapisi-o-vizite-v-okne-zapisi/) · [Задачник](https://support.yclients.ru/67-767-771-772--list-ozhidaniya-zadachnik/) |

## Что имеет смысл проектировать для «Ritmica»

1. Сначала явные точки расширения внутри собственного React-кода: тема клиентской записи, служебный статус на плитке визита, блок сведений о клиенте. Каждая точка принимает свой небольшой типизированный контекст.
2. Отделить выбор места в интерфейсе от полномочий. Для кабинета и публичного виджета нужны разные наборы данных, даже если компоненты используют общие токены оформления. При размонтировании визита или изменении филиала старые подписки и запросы завершаются.
3. Сначала поддержать доверенные модули самого продукта. Внешние скрипты в том же документе, партнёрский маркетплейс и выполнение кода расширений потребуют отдельной модели доступа, изоляции и поддержки.
4. Для публичной записи оставить бизнес-решения за сервером. Кнопки, тема и промоблок могут настраиваться отдельно от доступности, цены, прав записи и подтверждения платежа. [Оригинальный пример темы и гипотеза для «Ritmica»](example-color-picker.md)

## Навигация по первоисточникам

- [Раздел плагинизации](https://support.yclients.ru/67-833--plaginizaciya/) · [Примеры плагинов](https://support.yclients.ru/67-833-834-897--primery-plaginov-dlya-yclients/)
- [Frontend](https://support.yclients.ru/67-833-835--rukovodstvo-po-sozdaniyu-frontend-plagina/) · [Пакеты и workspaces](https://support.yclients.ru/67-833-835-839-909--rabota-s-monorepozitoriem-i-workspaces/) · [Особенности lockfile на Linux](https://support.yclients.ru/67-833-835-842-977--skript-dlya-peresozdaniya-package-lock-json-na-linux/)
- [Widget API](https://support.yclients.ru/67-833-835-899-920--widget-api/) · [Типы](https://support.yclients.ru/67-833-835-899-920-921--types/) · [Перечисления](https://support.yclients.ru/67-833-835-899-920-928--enums/) · [Методы](https://support.yclients.ru/67-833-835-899-920-935--metody/)
- [ERP](https://support.yclients.ru/67-833-835-845--plaginizaciya-erp-frontend/) · [Backend](https://support.yclients.ru/67-833-836--rukovodstvo-po-sozdaniyu-backend-plagina/) · [Быстрый старт PHP](https://support.yclients.ru/67-833-836-885--bystryj-start-dlya-razrabotki-php-plaginov/) · [Структура Symfony](https://support.yclients.ru/67-833-836-892--tipovaya-struktura-plagina-na-symfony/)
- [Маркетплейс](https://support.yclients.ru/67-68--razmeshenie-v-marketplejse-yclients/) · [Подключение](https://support.yclients.ru/67-68-191--podklyuchenie-integracii-cherez-marketplejs/) · [Отключение](https://support.yclients.ru/67-68-194--otklyuchenie-integracii-cherez-marketplejs-yclients/) · [Доступ к REST API](https://support.yclients.ru/67-68-199--dostup-k-api/)
