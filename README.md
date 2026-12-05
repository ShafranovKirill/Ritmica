# Ritmica

Бэкенд для отдельных кабинетов организаций, филиалов и публичной записи. Версии Elixir и Erlang/OTP зафиксированы в [.tool-versions](.tool-versions), зависимости — в [mix.lock](mix.lock).

[Документация проекта](docs/README.md) · [Материалы этапа разработки](development/README.md)

## Локальный запуск

Для загрузки фотофона и обложки нужны команды ImageMagick `identify`, `convert` и GNU `timeout`. Они входят в образ приложения.

Нужен PostgreSQL с расширением `btree_gist`. Миграция подключает его, если у пользователя миграций есть право `CREATE` на базу. Для отдельной локальной БД можно использовать контейнер.

```sh
docker run --rm -d --name ritmica-db -p 127.0.0.1:5432:5432 \
  -e POSTGRES_PASSWORD=postgres postgres:17-alpine
docker exec ritmica-db pg_isready -U postgres

mix local.hex --force
mix local.rebar --force
mix deps.get --check-locked
mix ecto.create
mix ecto.migrate
mix phx.server
```

`GET /health/ready` на порту 4000 возвращает 200, когда PostgreSQL доступен и схема приложения и Oban установлена. При проблемах с подключением или схемой отвечает 503. Базы по умолчанию — `ritmica_dev` и `ritmica_test`. Подключение можно задать через `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_USER`, `POSTGRES_PASSWORD` и `POSTGRES_DB`.

## Демо для просмотра

Из корня проекта выполните `./scripts/demo.sh`. Нужны Docker, Elixir и Erlang версий из `.tool-versions`, Hex, Rebar и `flock`. Скрипт запускает PostgreSQL 17 в контейнере `ritmica-demo-postgres`, применяет миграции и запускает сервер на `127.0.0.1:4000`. При первом запуске создаёт студию с двумя специалистами, услугами, ежедневными сменами, шестью клиентами, шестью записями на ближайшие три дня и двумя групповыми занятиями на завтра.

- [Гостевая запись](http://127.0.0.1:4000/public/ritmica-demo/form) открывается без входа.
- [Кабинет владельца](http://127.0.0.1:4000/) — `owner@example.test`. При первом входе выберите «Регистрация» и задайте пароль. В дальнейшем вход по паролю. Код установки или восстановления лежит в `tmp/demo-mail/owner@example.test.txt`. «Обзор дня» находится сразу после «Журнала».
- [Кабинет оператора](http://127.0.0.1:4000/operator/sign-in) — `operator@example.test`. Пароль устанавливается так же. Письмо сохраняется в `tmp/demo-mail/operator@example.test.txt`.

Для проверки восстановления по телефону у демовладельца привязан номер `+1 202 555 0142`. Локальный SMS-код сохраняется в `tmp/demo-mail/owner-sms.txt`. В рабочем окружении восстановление использует только подтверждённый номер в `workplace_credentials.verified_recovery_phone` и платформенное подключение SMS Aero.

Остановите сервер через Ctrl+C. База `ritmica_demo` сохраняется в Docker-томе `ritmica-demo-data`. Та же команда поднимет студию с вашими изменениями. Даты демонстрационных записей отсчитываются от первого запуска.

## Локальные проверки

```sh
mix format --check-formatted
MIX_ENV=test mix compile --warnings-as-errors
MIX_ENV=test mix ecto.create
MIX_ENV=test mix ecto.migrate
MIX_ENV=test mix ecto.migrate
mix test

elixir scripts/test_groups.exs matrix
group_files="$(elixir scripts/test_groups.exs files foundation)"
mapfile -t paths <<< "$group_files"
mix test "${paths[@]}"

docker build -t ritmica:local .
```

Для прогона других групп используйте `catalog`, `scheduling`, `channels`, `payments` или `growth` вместо `foundation`. Карта групп находится в [scripts/test_groups.exs](scripts/test_groups.exs), состав каждой группы и seed выводятся в CI.

Настройки сервисных писем, клиентского входа по email и Postbox описаны в [инструкции по эксплуатации почты](docs/email-operations.md).

## Mix release

Образ получает настройки при запуске. Для миграций в уже созданной БД передайте `DATABASE_URL` и установите `PHX_SERVER=false`. Обычный запуск контейнера включает HTTP и требует также `SECRET_KEY_BASE` и `PHX_HOST`. По умолчанию приложение слушает порт 4000. `PORT` и `POOL_SIZE` задаются при запуске.

```sh
# Подключите оба запуска к сети, в которой доступен PostgreSQL.
docker run --rm --network ritmica-net -e DATABASE_URL -e PHX_SERVER=false \
  ritmica:local eval 'Ritmica.Release.migrate()'
docker run --rm --network ritmica-net -p 127.0.0.1:4000:4000 \
  -e DATABASE_URL -e SECRET_KEY_BASE -e PHX_HOST ritmica:local
curl --fail http://127.0.0.1:4000/health/ready
```

После первого прогона GitHub Actions добавьте проверку `Backend required` в защиту `develop` и `main`. Успешный push публикует SHA-тег в GHCR. Тег ветки продвигается по digest с проверкой истории коммитов.

[Результат и операции этапа 01](development/backend-stages/01-result.md) · [Результат и операции этапа 02](development/backend-stages/02-result.md) · [Результат и операции этапа 03](development/backend-stages/03-result.md) · [Результат и операции этапа 04](development/backend-stages/04-result.md) · [Результат и операции этапа 05](development/backend-stages/05-result.md) · [Этапы разработки](development/backend-stages/README.md) · [CI и тестирование](docs/ci.md) · [ТЗ](docs/backend-spec.md)
