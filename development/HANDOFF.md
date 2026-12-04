# Решения по документации

- Материалы разработки, исследования и снимки интерфейсов хранятся в [development](README.md). Карточки этапов и результаты проверок остаются рядом друг с другом.
- Актуальные требования, карта ответственности модулей и интеграции хранятся в [docs](../docs/README.md).
- Справка провайдера содержит локальное описание используемого контракта, ссылку на официальный источник и, где доступно, машиночитаемую спецификацию. За состоянием подключения следите по коду и проверкам пилота.

## Бэкенд административных кабинетов, 4 декабря 2026 года

Рабочая ветка основана на актуальных `origin/develop` и `feat/messaging-and-email-login`. Локальная ветка разработки также включает коммит базы знаний. Рабочий вход использует отдельный подтверждаемый почтой канал. Базовый путь сотрудника — `/admin/sign-in`, оператора — `/operator/sign-in`. Для уже заведённых сотрудников и операторов доверенная консоль связывает заранее проверенный рабочий адрес через `Ritmica.Workplace.provision_address(account_id, email)`. Новые рабочие приглашения создаёт `Ritmica.Identity.invite_staff/7`.

| Путь | Серверная точка входа | Проверка |
| --- | --- | --- |
| Вход, приглашение, рабочая область | `Workplace`, `Identity`, `Organizations.list_for_account/1`, `WorkplaceAuth` | `test/foundation/workplace_test.exs`, браузер |
| Журнал, график, визит | `Journal.list/6`, `Journal.page/7`, `Journal.sessions/6`, `Scheduling.Visit`, `Notes` | `test/scheduling/admin_visit_test.exs`, `bookings_test.exs`, `concurrency_test.exs` |
| Посещение, исправление, оплата визита | `Visit.mark_attendance/6`, `Bookings.preview_correction/5`, `Bookings.correct/8`, `Payments.booking_details/3` | `test/scheduling/admin_visit_test.exs`, `test/payments/payments_test.exs` |
| Смены, занятия, массовая отмена | `Scheduling.list_rules/4`, `ShiftCancellations.preview/5`, `preview_session/4`, `request_code/6`, `confirm_code/7`, `confirm/5`, `progress/3` | `test/channels/channels_test.exs`, `test/foundation/workplace_test.exs`, `test/payments/payments_test.exs` |
| Клиенты, команда, услуги | `Customers.search/6`, `Identity.list_memberships/2`, `Registries.list/4`, `Catalog.list_offerings/3` | `test/foundation/admin_deployment_test.exs`, `test/scheduling/bookings_test.exs` |
| Реестры денег, чеков, пакетов | `Registries.list/4`, `Payments.journal/3`, `Passes.history/3`, `Certificates.history/3` | `test/payments/payments_test.exs` |
| CRM, реклама, отчёты, зарплаты | `CRM.segments/2`, `CRM.segment_members/3`, `Campaigns.results/3`, `Analytics.report/5`, `Reports`, `Payroll.history/5` | существующие проверки группы `growth` |
| Лист ожидания, окна, доставка, аудит, Excel | `Waitlist`, `Scheduling.availability/6`, `Notifications.list_deliveries/2`, `Audit.list_for_organization/2`, `DataExchange` | `test/channels/channels_test.exs`, тесты почты, скачивание через рабочую сессию |
| Подключение и блоки | `Organizations.Onboarding`, `Organizations.preview_blocks/3`, `set_blocks/4` | `test/foundation/admin_deployment_test.exs` |
| Адрес и выпуск сайта | `SiteAddresses`, `Publication.save_draft/4`, `mark_ready/4`, `publish/4`, `rollback/3`, `unpublish/2` | `test/foundation/admin_deployment_test.exs`, `test/channels/channels_test.exs` |

На PostgreSQL 17 проверена миграция чистой схемы и базы, подготовленной на почтовой ветке. У старого визита появляется ревизия 1, у сайта сохраняется опубликованная версия, количества событий и заданий совпадают. В браузере проверены вход тестовым письмом, прямая ссылка, сохранение черновика после перезагрузки и смены вкладки, одно событие истории и возврат на исходную дату. План поиска по имени на 10 001 синтетическом клиенте использует порядок по первичному ключу и останавливается после достижения предела. Точный телефон использует составной индекс организации и телефона. На 10 001 синтетическом визите выборка недели с фильтрами исполнителя и отметки посещения вернула первые 51 строку за 1,3 мс на локальной базе. План выбрал последовательное чтение с сортировкой.

Перед эксплуатацией настройка почтового транспорта и `RITMICA_SITE_DNS_TARGET` проверяется на тестовых реквизитах. Для собственного домена используется TXT `_ritmica-verification.<домен>`, CNAME на заданный адрес входа и проверка сертификата по имени домена. Владельцам действующих организаций требуется сообщить, что массовая отмена теперь выдаётся администраторам отдельно. При откате приложения схема и журналы сохраняются, поскольку новый жизненный цикл может создать сочетания записей, которые старые ограничения не поддерживают.

Полная экранная приёмка всех модулей, проверка собственного домена на живом DNS и HTTPS, живые почтовые и платёжные проверки остаются открыты. Новые постраничные контракты добавлены для журнала, поиска клиентов и административных реестров. Участники сегмента и результаты кампании также поддерживают страницы с сохранением прежних методов. Полная сверка полей, фильтров и планов PostgreSQL по всем экранам ещё предстоит.

Проверки на этапе подготовки PR: 74 целевых теста, компиляция с предупреждениями как ошибками, форматирование, карта CI и проверка diff. Локальный образ прошёл миграции, проверку готовности, выдачу браузерного JavaScript и рабочего входа. PR #2 открыт как черновик, код отправлен в `feat/admin-backend-review`. Почтовая ветка сохраняет собственный PR #1. Код локальной ветки и ветки ревью совпадает.

[Последний прогон CI для PR #2](https://github.com/ShafranovKirill/Ritmica/actions/runs/47309325889) прошёл все шесть групп тестов, форматирование, компиляцию и сборку образа. Публикация образа предусмотрена после интеграции.
