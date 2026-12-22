# Владельцы и зависимости

Для изменений расписания сверяй [карту ответственности](../docs/modules/schedule-reads.md#owners). Master и Pro используют один сценарий расчёта и записи. Различия ввода рабочего времени остаются у источника.

Для новых и существенно изменяемых операций применяй [контракт фасада](../docs/specs/schedule-reads-spec.md#maintenance) и [вопросы ревью](review.md#review).

Перед изменением API, зависимостей или mix.exs найди операцию в [карте модулей](../docs/modules/README.md). Сверь с реальным вызывающим кодом. Пиши через публичную команду владельца данных. Не экспортируй внутренние схемы, запросы или воркеры для обхода границы.

[SiteReview.publish/4](../lib/ritmica_web/live/operator/site_review.ex) сверяет компанию и ревизию события с просмотром. Передавай в [Publication.publish_reviewed/4](../lib/ritmica/publication.ex) снимок из серверного состояния. Не подставляй свежие данные вместо просмотренных.

```elixir
review = %{org: org, form_id: page.id, revision: page.revision,
           version_id: page.version_id, primary_form_id: page.primary_form_id,
           address: page.address}
Publication.publish_reviewed(actor, org, review, key)
```

Результат имеет тип `{:ok, %{version: pos_integer(), url: String.t()}} | {:error, term()}`. Сохраняй причину отказа. [PublishReviewed](../lib/ritmica/publication/publish_reviewed.ex) внутри Publication открывает транзакцию и вызывает общие реализации готовности и выпуска. Проверь [порядок повтора](domain.md) и [откат при смене адреса](../test/channels/publication_workplace_test.exs#L56). Прямые вызовы Repo и внутренней команды из SiteReview запрещены.

Сравни до и после изменения вывод `MIX_ENV=test mix xref graph --format cycles`, проверь прямые обращения к Repo и обратные вызовы веба по исходникам. Веб-слой не открывает транзакции через Repo, Access или Customers. Для журнала используй [Bookings.save_journal_entry/7](../lib/ritmica/bookings.ex), для очереди — [Waitlist.add_entry/6](../lib/ritmica/waitlist.ex). В [карте этапа 6](../development/modularity/06-report.md) указаны владельцы чтения и оставшиеся исключения. Выполни обязательную проверку CI из корня после установки зависимостей. Граф компиляции сам по себе не подтверждает соблюдение прав.

```sh
MIX_ENV=test mix deps.compile
MIX_ENV=test mix run --no-start --no-compile scripts/boundaries.exs
MIX_ENV=test mix xref graph --format cycles --fail-above 0
```

Скрипт сам запускает полную компиляцию с трассировкой. Назначь новому модулю владельца в [реестре](../scripts/boundaries/modules.txt), сверь [разрешённые направления](../scripts/boundaries/owners.txt). Держи [список исключений](../scripts/boundaries/exceptions.txt) пустым. Новая строка останавливает проверку. Для межмодульного вызова проверь операцию, владельца и получателя, добавь пример отказа. [Примеры и формат](../development/modularity/02-report.md) включают различие между запросом, контекстом и вычислением версии.
