# Хранение и миграции

При изменении источника проекции проверь [контракт хранения](../docs/engineering/schedule-projections.md#storage), владельца, совместимость схем и актуальность ранее рассчитанных дней. Сверь стадию внедрения по [очереди](../development/schedule-reads/README.md).

При изменении схемы БД обнови [снимок tbls](../docs/engineering/database/README.md) командой `scripts/db_schema.sh`. Проверь изменения `schema.json` и выполни `scripts/db_schema.sh --check`. Сохраняй снимок вместе с миграцией.

Для Repo, Ecto и фоновых заданий сверь [карту таблиц](../priv/organization_storage/tables.tsv) и [контракт хранения](../priv/organization_storage/README.md). Общие миграции находятся в [priv/repo/migrations](../priv/repo/migrations). Маршрут компании хранится в platform, аккаунты и очередь общие. Мигратор схем компании отвечает за версию локальных таблиц.

Команда берёт маршрут FOR SHARE до членства и бизнес-строк. Мигратор блокирует маршрут эксклюзивно. В отдельном процессе заново выбери компанию. Не полагайся на локальный ID или состояние предыдущего соединения. Для фото сверь компанию, исполнителя и активный ресурс в [Media](../lib/ritmica/media.ex) после [проверки доступа](security.md).

В ritmica_test проверь [создание новой компании](../test/foundation/organization_provisioning_test.exs), [обновление существующей и повтор миграции](../test/foundation/organization_migrator_test.exs), [совпадающие ID и фоновые задания](../test/foundation/organization_storage_test.exs). При изменении схемы проверь также чистую установку и переход с предыдущей версии на одноразовой базе. Демо для этого запрещено.

В кабинете входы с явным контекстом находятся в [Access](../lib/ritmica/access.ex) — for_account, for_account_locked и for_account_in_block. Для доверенной компании используй OrganizationStorage.run/2. Даже две компании в public нельзя вкладывать в один контекст. [Матрица входов и проверка очистки](../development/modularity/07-report.md).

Для [дневной проекции](../development/schedule-reads/08-report.md) номер маршрута v25 не подтверждает наличие расширения. Проверь полную синхронизацию OrganizationMigrator.run и таблицу availability_scopes в каждой схеме. Не используй projected_revision и intervals для готовности формата 2. Сохраняй тесты прежнего воркера и встречных переносов.

Для [регистрации изменений](../development/schedule-reads/09-report.md) проверяй версию дня и родительские версии в той же транзакции. В обеих схемах прогони [сценарии регистрации](../test/scheduling/availability_changes_test.exs). Для гонки используй независимые соединения и pg_blocking_pids. До включения обработчика сохраняй прямое чтение и выключенную очередь availability.
