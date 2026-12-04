# Платформа «Ritmica» — кабинеты, бронирование, сайты и встраивание

Проверка публичной документации и файлов лицензий 3 декабря 2026 года. Контекст — локальные бизнес-требования «Ritmica». Названия сущностей и порядок проверки ниже предложены для будущей реализации.

## Как использовать открытые компоненты для кабинетов бизнесов

### Takeaway

Phoenix, Ecto и PostgreSQL дают готовые механизмы сессий, контекста запроса и защиты связей в базе. Организации, филиалы, приглашения, публикации и правила полномочий следует описать в контексте самого продукта.

### Cited Findings

- [Phoenix](https://github.com/phoenixframework/phoenix) распространяется по [MIT](https://github.com/phoenixframework/phoenix/blob/main/LICENSE.md). Генератор phx.gen.auth создаёт учётную запись, сессию и базовый scope пользователя. Phoenix поддерживает свои scopes для организации и прав. Сгенерированные контроллеры и контексты передают scope, а дефолтный пример привязан к пользователю. [Phoenix Scopes](https://hexdocs.pm/phoenix/scopes.html) · [Генератор auth](https://hexdocs.pm/phoenix/Mix.Tasks.Phx.Gen.Auth.html)
- [Ecto SQL](https://github.com/elixir-ecto/ecto_sql) — [Apache-2.0](https://github.com/elixir-ecto/ecto_sql/blob/master/LICENSE.md). Руководство Ecto показывает общую схему с org_id, автоматическое добавление условий через prepare_query/3 и составные внешние ключи. В руководстве отдельно сказано, что такой callback фильтрует основной источник запроса, а связи при JOIN защищаются составными ключами. Альтернативный механизм префиксов создаёт отдельную схему и увеличивает работу с миграциями. [Ecto Multi tenancy with foreign keys](https://hexdocs.pm/ecto/multi-tenancy-with-foreign-keys.html) · [Ecto Multi tenancy with query prefixes](https://hexdocs.pm/ecto/multi-tenancy-with-query-prefixes.html)
- PostgreSQL выпускается под [PostgreSQL License](https://www.postgresql.org/about/licence/). В PostgreSQL Row-Level Security ограничивает обычные операции с записями, при включённом RLS без подходящей политики действует default deny. superuser и роль BYPASSRLS обходят RLS, владелец таблицы обычно тоже. [PostgreSQL 18 Row Security](https://www.postgresql.org/docs/18/ddl-rowsecurity.html)
- [Phoenix LiveView](https://github.com/phoenixframework/phoenix_live_view) — [MIT](https://github.com/phoenixframework/phoenix_live_view/blob/main/LICENSE.md). [Phoenix Storybook](https://github.com/phenixdigital/phoenix_storybook) — [MIT](https://github.com/phenixdigital/phoenix_storybook/blob/main/LICENSE.md), отдельный просмотрщик Phoenix-компонентов, если команда выберет их для внутренних форм и предпросмотра. Он полезен для демонстрации пустых состояний и ошибок без доступа к рабочим данным. [Phoenix Storybook](https://github.com/phenixdigital/phoenix_storybook)

### Inferences

- Для одной таблицы филиалов достаточно явного org_id, а дочерние ссылки на филиал, сотрудника, форму и запись можно связывать ключом из org_id и ID сущности. Membership хранит доступ пользователя к организации, роль и разрешённые филиалы. Публичная форма получает scope опубликованного объекта. Операторская панель, служебные задачи и выгрузки также работают в явном контексте бизнеса. Основания — [Scopes](https://hexdocs.pm/phoenix/scopes.html) и [Ecto Multi tenancy](https://hexdocs.pm/ecto/multi-tenancy-with-foreign-keys.html).
- В командной операции «создать бизнес» полезно объединить организацию, первый филиал, черновик формы, приглашение и запись о повторяемом запросе в одну транзакцию. Приглашение отправляется после успешной фиксации, уведомление можно поставить в очередь в той же транзакции. Проверьте два независимых бизнеса, второй филиал и повтор кнопки после потери ответа. [Ecto.Multi](https://hexdocs.pm/ecto/Ecto.Multi.html) · [Oban insert в Multi](https://hexdocs.pm/oban/Oban.html#insert/3)
- Если выбирается RLS как дополнительная защита, приложение должно ходить под подходящей ролью, а контекст организации с пулом соединений нужно устанавливать в пределах операции и тестировать. Первичная модель полномочий всё равно должна явно описывать membership и операции пользователя. [PostgreSQL 18 Row Security](https://www.postgresql.org/docs/18/ddl-rowsecurity.html)

### Gaps

- Набор зависимостей и версия проекта ещё не зафиксированы. Никакие найденные генераторы не запускались. Нужны выбор состава ролей и проверка доступов на двух организациях по всем входам, включая фоновые задачи и выгрузки.

## Как обеспечить одну бронь при параллельных запросах

### Takeaway

Занятость специалиста должна защищаться в базе в той же транзакции, где фиксируется визит. Для повторов заявки и для фоновых отправок нужны отдельные гарантии.

### Cited Findings

- PostgreSQL поддерживает tstzrange для диапазона timestamp with time zone и оператор пересечения &&. EXCLUDE USING gist вместе с btree_gist позволяет запретить пересечение диапазонов у одной сущности. Составные ограничения могут комбинировать организацию, идентификатор специалиста и пересечение времени. Частичное EXCLUDE WHERE подходит, когда учитываются только состояния, занимающие время. Две соседние встречи допустимы при полуоткрытых интервалах [начало, конец). [Range types и constraints](https://www.postgresql.org/docs/18/rangetypes.html#RANGETYPES-CONSTRAINT) · [CREATE TABLE — EXCLUDE](https://www.postgresql.org/docs/18/sql-createtable.html) · [btree_gist](https://www.postgresql.org/docs/18/btree-gist.html)
- Ecto поддерживает обработку нарушения ограничения через exclusion_constraint в changeset. Ecto.Multi группирует операции в транзакцию, а Repo.transact с обычным управлением потоком подходит для простых статических операций. [Ecto.Changeset.exclusion_constraint](https://hexdocs.pm/ecto/Ecto.Changeset.html#exclusion_constraint/3) · [Ecto.Multi](https://hexdocs.pm/ecto/Ecto.Multi.html)
- [Oban](https://github.com/oban-bg/oban) — [Apache-2.0](https://github.com/oban-bg/oban/blob/main/LICENSE.txt). Есть персистентные фоновые задания, расписание, повторные попытки и вставка заданий в бизнес-транзакцию. Уникальность OSS проверяется при постановке, не при исполнении, и документация отдельно отмечает возможные гонки. Более сильная уникальность механизма Smart относится к Oban Pro. [Oban](https://hexdocs.pm/oban/Oban.html) · [Unique Jobs](https://hexdocs.pm/oban/unique_jobs.html)
- Соглашение с ключом идемпотентности есть, например, в Stripe API: одинаковый ключ связывается с повтором согласованной операции и сравнением параметров. Это ориентир по интерфейсу, а детали обработки ошибок и срок хранения являются решениями конкретного продукта. [Stripe Idempotent requests](https://docs.stripe.com/api/idempotent_requests)
- [Swoosh](https://github.com/swoosh/swoosh) — [MIT](https://github.com/swoosh/swoosh/blob/main/LICENSE.txt), есть адаптеры для почты и локальный просмотр сообщений. Пригоден как библиотека отправки приглашений и напоминаний, доступность конкретных каналов и провайдеров определяется пилотом. [Swoosh adapters](https://hexdocs.pm/swoosh/Swoosh.html)

### Inferences

- Пусть одна строка занятости исполнителя покрывает весь учитываемый интервал визита, включая применимые буферы. Ручной и публичный пути пользуются одной командой, точка подтверждения проверяет разрешения и актуальность. При пересечении возвращается понятный конфликт, при удачном переносе старый интервал освобождается в той же операции. Направленный тест: два конкурентных запроса на один слот, два соседних интервала, перенос с конфликтом и освобождение после отмены. [PostgreSQL range constraints](https://www.postgresql.org/docs/18/rangetypes.html#RANGETYPES-CONSTRAINT) · [Ecto.Multi](https://hexdocs.pm/ecto/Ecto.Multi.html)
- В группе отдельная модель вместимости. Атомарно проверяется остаток мест конкретного занятия, а строка занятости тренера относится к занятию в целом. Если нужно учитывать временное удержание, статус и срок освобождения следует проверить до появления платёжного потока. Состояние просроченного удержания лучше переводить явной записью, чем пытаться выразить меняющееся время в предикате индекса. [PostgreSQL explicit row locks](https://www.postgresql.org/docs/18/explicit-locking.html#LOCKING-ROWS) · [PostgreSQL CREATE INDEX](https://www.postgresql.org/docs/18/sql-createindex.html)
- Для создания кабинета и подтверждения визита полезно хранить уникальный ключ повтора по организации и типу операции, отпечаток входа и результат в транзакции. Для приглашений и напоминаний — отдельный устойчивый ID отправки и проверка состояния визита перед отправкой. [Stripe idempotency as an example](https://docs.stripe.com/api/idempotent_requests) · [Oban Unique Jobs](https://hexdocs.pm/oban/unique_jobs.html)
- Для интервала хранить точные моменты, для отображения и повторений использовать часовой пояс филиала. Проверить некорректное или неоднозначное локальное время на переходах часового пояса, даже если большинство российских зон сейчас не меняют время дважды в год. [PostgreSQL date/time types and time zones](https://www.postgresql.org/docs/18/datatype-datetime.html#DATATYPE-TIMEZONES)

### Gaps

- Предлагаемые SQL-инварианты требуют собственного теста в реальной схеме «Ritmica». Точные статусы, буферы, составная услуга и политика удержаний ещё определяются. Доставка письма или SMS с внешним провайдером отрабатывается для выбранного провайдера отдельно.

## Как сделать сайты из шаблонов и собственные домены

### Takeaway

Для первых клиентов подойдёт общий шаблон из ограниченного набора блоков, данные которого хранит «Ritmica». Puck имеет смысл, когда пользователям действительно понадобится самим менять состав и порядок блоков. HTTPS и проверка права управлять сайтом — отдельные стадии подключения.

### Cited Findings

- [Puck](https://github.com/puckeditor/puck) — [MIT](https://github.com/puckeditor/puck/blob/main/LICENSE). Это React-редактор своих компонентов. Владелец приложения описывает допустимые поля, сохраняет payload из onPublish и передаёт его Render. Есть преобразования структуры и полей. Puck Cloud и дополнения Pro выделены в документации как отдельные предложения. [Puck editor](https://puckeditor.com/docs/editor/overview) · [Публикация и Render](https://puckeditor.com/docs/editor/data-and-rendering/save-and-render-pages) · [Миграция данных](https://puckeditor.com/docs/integrating-puck/data-migration).
- [Caddy](https://github.com/caddyserver/caddy) — [Apache-2.0](https://github.com/caddyserver/caddy/blob/master/LICENSE). Автоматический HTTPS управляет выпуском и обновлением сертификатов. On-demand TLS рассчитан в том числе на клиентские домены, требует ограничить разрешённые имена. Документация ask-проверки очерчивает быстрый поиск в собственных данных, а операции DNS и сети предлагается вынести из TLS-обработки. Хранилище сертификатов должно быть постоянным. [Automatic HTTPS](https://caddyserver.com/docs/automatic-https#on-demand-tls) · [Caddyfile on_demand_tls](https://caddyserver.com/docs/caddyfile/options#on-demand-tls)
- Let’s Encrypt различает проверки HTTP-01 и DNS-01. DNS-01 поддерживает wildcard, а отдельная staging-среда нужна для экспериментов без расхода производственных квот. [ACME Challenge Types](https://letsencrypt.org/docs/challenge-types/) · [Staging Environment](https://letsencrypt.org/docs/staging-environment/) · [Rate Limits](https://letsencrypt.org/docs/rate-limits/)
- Документация Cloudflare for SaaS отдельно описывает принадлежность hostname, проверку/выдачу сертификата и направление DNS-трафика. Это пример стадий платформы. [Hostname validation and certificate validation](https://developers.cloudflare.com/cloudflare-for-platforms/cloudflare-for-saas/domain-support/hostname-validation/)

### Inferences

- На старте достаточно полей главной страницы, услуг, команды, контактов и формы записи. Хранить черновик и снимки опубликованных версий с версией схемы блоков. Публикация и возврат меняют выбранную версию контента, а ссылка на организацию и форму остаётся прежней. Предпросмотр доступен оператору или по ограниченной ссылке, живой сайт читает опубликованную версию. Это совместимо с переходом к визуальному редактору позже. [Puck Save and render](https://puckeditor.com/docs/editor/data-and-rendering/save-and-render-pages)
- Начать с адреса «Ritmica» и добавлять клиентский поддомен после проверки стабильного сценария публикации. Отдельная сущность домена связывает уникальный нормализованный hostname с организацией и сайтом. Стадии для проверки: ожидает владение, подтверждён, ожидает DNS и/или TLS, активен, отключён. Для подтверждения можно выдать уникальный DNS TXT, для маршрутизации предъявлять уже активное назначение. Переназначение после удаления запускает новую проверку владения. Старый рабочий адрес сохраняется до активации нового. [Caddy Automatic HTTPS](https://caddyserver.com/docs/automatic-https#on-demand-tls) · [Cloudflare Hostname validation](https://developers.cloudflare.com/cloudflare-for-platforms/cloudflare-for-saas/domain-support/hostname-validation/)
- Домен клиента используется для публичной страницы. Операторская и владельческая сессия остаются на системном домене. Приёмка пилота: предпросмотр без публикации, что DNS и HTTPS показаны раздельно, публикация, смена контента, откат при неизменных записях, отключение домена и повторная активация после проверки владения. [Caddy HTTPS](https://caddyserver.com/docs/automatic-https) · [Puck Render](https://puckeditor.com/docs/editor/data-and-rendering/save-and-render-pages)

### Gaps

- Выбор хостинга, автоматизация IPv6, apex-домены и DNS-операции разных регистраторов не проверялись. Для пилота проще проверить один клиентский поддомен с CNAME, а apex оценивать отдельно. Проверенной переносимой библиотеки, которая решает владение доменом, полномочия организации и выпуск сертификатов целиком, не обнаружено.

## Как устроить встроенную запись без тяжёлого SDK

### Takeaway

Прямую ссылку можно дополнить маленьким загрузчиком для inline-формы и кнопки. Страница записи остаётся самостоятельным маршрутом «Ritmica», а код на стороне клиентского сайта управляет только показом и несколькими событиями.

### Cited Findings

- Cal.com показывает встроенный блок, плавающую кнопку и диалог по кнопке сайта, а также выбор темы и макета перед копированием кода. Calendly отдельно документирует собственную кнопку, динамические параметры и размер виджета. Это примеры интерфейса и подключения. [Cal.com Embed](https://site.cal.com/embed) · [Calendly Embed Recipes](https://developer.calendly.com/api-docs/overview/embedding/recipes)
- Браузер предоставляет iframe и postMessage. Для postMessage можно задавать точный targetOrigin, получатель может проверять origin и source. CSP frame-ancestors контролирует, страница какого сайта может встроить форму. WAI-ARIA описывает управление фокусом и Escape в модальных диалогах. [MDN postMessage](https://developer.mozilla.org/en-US/docs/Web/API/Window/postMessage) · [MDN frame-ancestors](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Content-Security-Policy/frame-ancestors) · [WAI-ARIA Modal Dialog Pattern](https://www.w3.org/WAI/ARIA/apg/patterns/dialog-modal/)
- Браузеры могут ограничивать сторонние cookie. Пригодность формы в iframe нужно проверять при ограниченных cookie, на мобильном и при возврате с оплаты. [MDN Third-party cookies](https://developer.mozilla.org/en-US/docs/Web/Privacy/Guides/Third-party_cookies)
- В опубликованных архивах npm у @calcom/embed-core 1.5.3 и @calcom/embed-snippet 1.3.3 файл package/LICENSE начинается с Cal.com Commercial License (EE). Это результат проверки конкретных архивов, а не предположение о лицензии по названию репозитория. [Метаданные embed-core 1.5.3](https://registry.npmjs.org/@calcom%2fembed-core/1.5.3) · [Метаданные embed-snippet 1.3.3](https://registry.npmjs.org/@calcom%2fembed-snippet/1.3.3)
- В npm-архиве coss 0.13.1 — MIT, в package.json есть экспорт coss/scheduling. Пакет представляет клиент для API COSS. Он содержит адаптер, вызывающий принадлежащий COSS сервис, и не является движком бронирования. В официальном продукте COSS встроенная запись использует iframe и короткоживущую сессию с ограниченной областью; официальное FAQ Cal.com переводит платформенный продукт в COSS Scheduling, документация Atoms помечена как legacy. Подходит как ориентир по контракту; подключение провайдера в рамках текущего исследования не оценивалось. [Метаданные coss 0.13.1](https://registry.npmjs.org/coss/0.13.1) · [COSS Embedding](https://coss.com/docs/scheduling/embedding) · [FAQ Cal.com](https://cal.com/faq) · [Atoms Legacy](https://coss.com/docs/atoms-deprecated/platform/introduction)
- Актуальный [iframe-resizer](https://github.com/davidjbradshaw/iframe-resizer) указывает [GPLv3 или коммерческую лицензию](https://github.com/davidjbradshaw/iframe-resizer/blob/master/LICENSE). Лицензию используемой версии следует сверять по её файлу, особенно перед поставкой скрипта на сайты клиентов.

### Inferences

- В прототипе начать с ссылки, iframe и при необходимости минимального JS для открытия и изменения высоты. Форму можно открыть как самостоятельную страницу при ограничениях браузера. Версионировать небольшой контракт событий, например готовность, высота и подтверждение записи. Указать точные origins, проверить источник, тип/структуру сообщений и не передавать в родительскую страницу контакты или произвольную разметку. Настройки темы передавать известными полями или по ID опубликованной формы. [MDN postMessage](https://developer.mozilla.org/en-US/docs/Web/API/Window/postMessage) · [MDN frame-ancestors](https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Content-Security-Policy/frame-ancestors)
- На пилотном сайте проверить две формы на одной странице, возврат фокуса после закрытия, высоту на телефоне, блокировку сторонних cookie, время записи, смену темы и корректное подтверждение. На вопросы о перехвате внешних платежей отвечать через конкретный сценарий оплаты, который будет выбран. [Calendly Embed Recipes](https://developer.calendly.com/api-docs/overview/embedding/recipes) · [WAI-ARIA Dialog](https://www.w3.org/WAI/ARIA/apg/patterns/dialog-modal/)

### Gaps

- Тестов на реальном сайте пилота не было. Нужно сверить политику способов оплаты, поведение браузеров, размер загрузчика и необходимость сторонней зависимости для авторазмера. Прямое копирование кода чужого embed оценивать по лицензии его конкретного пакета.
