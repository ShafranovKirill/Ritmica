# Владельцы и зависимости

Перед изменением API, зависимостей или mix.exs найди операцию в [карте модулей](../docs/modules/README.md). Сверь с реальным вызывающим кодом. Пиши через публичную команду владельца данных. Не экспортируй внутренние схемы, запросы или воркеры для обхода границы.

Для публикации начни с [SiteReview.publish/4](../lib/ritmica_web/live/operator/site_review.ex). Веб пока открывает Repo.transact и последовательно вызывает mark_ready и [Publication.publish/6](../lib/ritmica/publication.ex). Это существующее исключение до этапа 5. Решения о версии и повторе принадлежат Publication. Сохрани [порядок проверок](domain.md).

Сравни до и после изменения вывод `MIX_ENV=test mix xref graph --format cycles`, проверь прямые обращения к Repo и обратные вызовы веба по исходникам. Например, [StaffPhotoController](../lib/ritmica_web/controllers/staff_photo_controller.ex) пока сам читает данные. Не добавляй такие обходы. Выполни обязательную проверку CI из корня после установки зависимостей. Граф компиляции сам по себе не подтверждает соблюдение прав.

```sh
MIX_ENV=test mix deps.compile
MIX_ENV=test mix run --no-start --no-compile scripts/boundaries.exs
```

Скрипт сам запускает полную компиляцию с трассировкой. Назначь новому модулю владельца в [реестре](../scripts/boundaries/modules.txt), сверь [разрешённые направления](../scripts/boundaries/owners.txt). Удаляй [исключения](../scripts/boundaries/exceptions.txt) вместе с последним использованием. Не обновляй список автоматически. [Примеры и формат](../development/modularity/02-report.md) включают различие между запросом, контекстом и вычислением версии.
