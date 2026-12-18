# Этап 7. Изоляция, права, подпись и повторы

18.12.2026 · вход `334fc35` · `codex/athena-modularity` · база `origin/develop` на `50ca414` сверена по ls-remote и rev-list. [Порядок](https://app.notion.com/p/43a31ec95e448133b790e012316e4f20) · [ТЗ](https://app.notion.com/p/43a31ec95e44815fbc7fd4529df7c0ae) · [Карточка](https://app.notion.com/p/43a31ec95e4481fbb85bdf892d16decc).

- [x] 7.1. [Access](../../lib/ritmica/access.ex) открывает транзакцию кабинета, [OrganizationStorage](../../lib/ritmica/organization_storage.ex) выбирает маршрут, [Repo](../../lib/ritmica/repo.ex) ограничивает контекст парой компании и схемы. Вложенный переход между двумя legacy-компаниями запрещён даже с одинаковым префиксом public. При выходе и исключении восстанавливается прежний контекст. Веб использует [Revision.of/1](../../lib/ritmica/revision.ex), прежние вызовы Repo делегируют расчёт и проверку.
- [x] 7.2. Identity делегирует создание аккаунтов, выборку команды, сравнение полномочий и проверку первого владельца модулям [Accounts](../../lib/ritmica/identity/accounts.ex), [Team](../../lib/ritmica/identity/team.ex), [PermissionReport](../../lib/ritmica/identity/permission_report.ex) и [FirstOwner](../../lib/ritmica/identity/first_owner.ex). Проверки работают на сервере при каждом вызове. Подпись и источник URL подключены при запуске.
- [x] 7.3. [Command.run/6,7](../../lib/ritmica/command.ex) принадлежит Core. Все потребители, включая Customers, Payments и Refunds, используют один механизм. В транзакции вызывающей стороны после допуска захватывается уникальная тройка organization_id, operation, key через INSERT ON CONFLICT DO NOTHING. Сравнивается SHA-256 детерминированного Erlang-терма. Отдельные функции кодируют и читают JSON с ключом booking_ids. Несовпадение или незавершённый результат даёт idempotency_conflict. Ошибка команды требует отката внешней транзакции.

## Матрица полномочий и хранения

| Вход | Допуск и область | Отказ |
| --- | --- | --- |
| Администратор платформы | Access.run_operator после проверки аккаунта. В кабинете требуется действующий визит оператора именно в эту компанию | Одна сессия /admin не даёт прав /panel. Завершение визита лишает доступа |
| Владелец, администратор и исполнитель | Access.run, run_locked, run_in_block либо for_account с явным контекстом. Сначала маршрут FOR SHARE, затем при необходимости блокировка компании и Blocks.check_enabled, активное членство FOR SHARE и Permissions.allowed?. Permissions.for_action вычисляет область одной операции | Сетевое чтение не даёт запись. Назначения, профиль исполнителя и «только свои» ограничивают доступ. При отсутствии компании for_account возвращает organization_required, run возвращает forbidden |
| Публичная форма | Сервер разрешает опубликованную форму и её компанию. ClientLogin.Session проверяет поток, EmailChallenges проверяет код по области и назначению, EmailContacts управляет согласием и контактом | Успешный вход клиента не даёт рабочей роли. Идентификатор из запроса не выбирает схему |
| Фоновая задача | OrganizationJobs.transaction восстанавливает маршрут из доверенного organization_id при каждом запуске. nil сохранён для старых заданий в public. Для нового задания студии передавать и компанию, и локальный ID | Повторно проверяется версия схемы. Локальный ID не переносит контекст между процессами |

Внутри callback использовать явно выданный префикс либо Repo.with_organization. prepare_query и insert_all учитывают префикс. Без контекста доступ к public нужен общим и прежним таблицам, поэтому отсутствие маршрута у команды студии проверяет вход. [Матрица кабинета](../../test/workplace/admin_access_matrix_test.exs) · [Политики](../../test/foundation/organization_permissions_test.exs) · [Изоляция](../../test/foundation/organization_storage_test.exs).

## Совместимость и ревью

До переноса добавлены исполняемые образцы на старом API. В тесте подпись строится старым способом через Phoenix.Token и Endpoint с относительным временем, чтобы образец не устаревал. Предложение проверяется в обе стороны. Проверены подмена назначения, формы, компании в области подтверждения и истечение. В двух компаниях с одинаковым ключом сохранены разные ответы [12] и [13]. [Гонка двух соединений](../../test/foundation/concurrency_test.exs) проверяет исполнение один раз, повтор и формат новой строки для старого читателя.

| Удалена прямая связь с Endpoint | Сохранённый контракт |
| --- | --- |
| Workplace | workplace operation, 300 с, аккаунт и назначение. [BaseURL](../../lib/ritmica/base_url.ex) получает прежний URL для /panel/invite |
| Waitlist | HMAC-SHA256 от прежних данных с тем же secret_key_base |
| Publication.OfferQuote | classic booking offer, 900 с, форма, версия, выбор и условия |
| Publication.Funnel | public-booking-funnel-v1, 3600 с, форма, версия, политика, путь и источник |
| Scheduling.AttendanceCorrection | visit correction, 600 с, автор, компания, визит, ревизия, цель и digest |

[Application](../../lib/ritmica/application.ex) передаёт функции чтения текущей конфигурации и URL. [Signing](../../lib/ritmica/signing.ex) не хранит копию секрета. Из OrganizationStorage удалены вызовы Access, Audit и Blocks. Identity больше не вызывает Organizations.lock. Запрет вебу открывать транзакции распространён на перенесённые операции Access. Проверка границ продолжает запрещать новые обратные связи. Остались прежние исключения доступа к схемам Identity и связей с Workplace, почтой и другими контекстами в [реестре](../../scripts/boundaries/exceptions.txt). Их нужно учитывать на следующих этапах и сверить к этапу 12.

Сравнение с Athena 70d6d55. Identity.Acl и Content.Policy разделяют проверку полномочий и выборку. XpLedger использует уникальность в БД при повторной доставке. Ritmica дополнительно возвращает сохранённый результат и проверяет входные данные.

## Проверки и откат

- Тестовая БД ritmica_test, временный PostgreSQL 17 Alpine. MIX_ENV=test, VIX_COMPILATION_MODE=PLATFORM_PROVIDED_LIBVIPS, mix ecto.create и mix ecto.migrate. Демо не использовалось.
- До переноса из 36 проверок одна потребовала корректировки фикстуры. Исключение внутри второй транзакции помечало внешнюю для отката. Восстановление вложенного контекста проверено напрямую через Repo.with_organization, выход из транзакции отдельно. Исправленная проверка прошла на старом коде.
- Полный mix test перед последними правками ревью, seed 717771, 625 тестов, 0 ошибок, 2 исключены. Затем разделены выбор области Permissions, проверка Blocks и захват ключа, устранён вызов Identity → Organizations.lock, усилена проверка сохранённой строки.
- Итоговые mix format --check-formatted, mix compile --warnings-as-errors, elixir scripts/test_groups.exs matrix, git diff --check и проверка изменённых ссылок прошли. MIX_ENV=test mix run --no-start --no-compile scripts/boundaries.exs проверил 517 модулей, 9 193 связи, 1 320 исключений (−44). В mix xref graph --format cycles прежняя группа из 330 файлов разделилась на группы домена (157), веба (136) и хранения (3). Пара платежного провайдера сохранилась. Всего 4 группы вместо 2.
- После ревью mix test, seed 134528, 136 тестов, 0 ошибок. Файлы foundation/{organization_storage,organization_permissions,concurrency,boundaries,organization_migrator,organization_provisioning,organizations}, workplace/{admin_access_matrix,workplace_access}, channels/{classic_booking,email_challenges}, payments/{payments,finance_workplace}, scheduling/{bookings,admin_visit} под test с суффиксом _test.exs.
- RITMICA_BROWSER=1 mix test test/browser, Chrome, 2 теста, 0 ошибок. Проверены диалоги, клавиатура, возврат фокуса, ширины 390 и 1440 px. Сборка и удалённый CI не запускались, workflow, кэш и версии не менялись.

Для отката вернуть коммиты этапа в обратном порядке через git revert. Миграций нет. Оставить прежний секрет и строки booking_commands, проверить старые ссылки, запись и повтор. Далее 8.1. Перед изменениями сохранить выборки каталога, доступности и расписания на одинаковых данных.
