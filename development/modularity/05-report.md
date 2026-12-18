# Афина · этап 5 из 12 · пилот фасада публикации

18.12.2026 · Вход `c806904`, ветка `codex/athena-modularity`, база `origin/develop 50ca414` проверена через ls-remote и rev-list. [Этап 4](04-report.md) · [Карточка 5](https://app.notion.com/p/43a31ec95e4481fbb85bdf892d16decc) · [ТЗ](https://app.notion.com/p/43a31ec95e44815fbc7fd4529df7c0ae).

## [x] 5.1. Поведение до переключения

[Проверки кабинета](../../test/channels/publication_workplace_test.exs) и [история адресов](../../test/channels/public_booking_forms_test.exs) прошли на прежнем пути, 15 из 15. Для отказов сравниваются вся строка основной формы с полями готовности, версии компании и последовательность событий готовности и активации.

| Сценарий | До и после |
| --- | --- |
| Успех | Готовность ревизии 2 от владельца, одна новая активная версия, URL /form, ready → activated |
| Тот же автор, форма, ключ и ревизия после смены адреса | Прежние ID и URL, неизменные версии, ещё одно ready |
| Тот же ключ для новой ревизии | idempotency_conflict, новая готовность откатывается |
| Смена адреса или основной формы для нового ключа | stale_address, состояние сохранено |
| Смена версии или правка черновика | stale с текущим ID версии или ревизией |
| Подмена компании или ревизии события | publication_not_ready |
| Отзыв членства до повтора | forbidden до выдачи старого результата |

## [x] 5.2. Одна транзакция

[Publication](../../lib/ritmica/publication.ex) передаёт в [PublishReviewed](../../lib/ritmica/publication/publish_reviewed.ex) закрытые функции готовности и выпуска. Отдельные команды используют те же реализации. Сохранены проверка доступа до поиска повтора и проверка просмотренных значений только для нового ключа. Как в Athena main 70d6d55 (Learning и Content.SearchIndex.persist), фасад отделён от владельца транзакции. Задания в очередь не добавлялись.

[PublicCache](../../lib/ritmica/publication/public_cache.ex) заполняется при чтении каталога и конфигурации. На пути записи нет преждевременного обновления ETS. Тест прогревает публичную форму, вызывает отказ выпуска после готовности и сравнивает весь ответ повторного чтения. Отдельный тест нового фасада отклоняет чужой и неполный снимки.

## [x] 5.3. Граф и ревью

До, по [исходному графу](02/graph.txt) и коду c806904

```text
SiteReview.publish → Repo.transact → Publication.mark_ready/5 → Publication.publish/6
SiteReview.{draft,version} → Publication.PublishedForm.limit_catalog/2
```

После переключения [SiteReview](../../lib/ritmica_web/live/operator/site_review.ex)

```text
SiteReview.publish → Publication.publish_reviewed/4 → PublishReviewed.run/3
  → Repo.transact → do_mark_ready → do_publish
SiteReview.{draft,version} → Publication.limit_catalog/2 → PublishedForm.limit_catalog/2
```

Единственный путь записи. В [инструкции](../../.agents/architecture.md) добавлены тип результата и пример отката. Проверка scripts/boundaries.exs показала 506 модулей вместо 505, 9 044 связи, 1 628 исключений вместо 1 632. У SiteReview осталось ноль исключений. [Тесты политики](../../test/foundation/boundaries_test.exs) и отдельная подстановка обоих запрещённых рёбер в текущий список дали Forbidden для Repo.transact/1 и PublishReviewed.run/3. В mix xref graph --format cycles осталось две компоненты. Первая выросла с 325 до 326 файлов за счёт команды с зависимостью от Repo, вторая сохранила два файла. Число compile и export не изменилось.

## Приёмка и возврат

На отдельном PostgreSQL 17 после ecto.create и ecto.migrate для ritmica_test прошли 49 тестов из семи файлов (publication_workplace, public_booking_forms, channels, boundaries, organization_provisioning, organization_migrator, organization_storage). В сценариях блокировок воркеры сообщали lock_not_available. Прошли mix format --check-formatted, MIX_ENV=test mix compile --warnings-as-errors, матрица девяти групп, проверка границ и git diff --check. Полный CI, Docker и браузер не запускались. Интерфейс, схема и сборка не менялись.

Откатить коммит реализации целиком вместе с реестром и исключениями, вернуть прежний вызов только в SiteReview. Миграций и двойной записи нет. Далее 6.1 — транзакции журнала и листа ожидания.
