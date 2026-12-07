# Ritmica

Ritmica — веб-приложение для студий и сетей филиалов. Клиенты записываются на услуги и занятия через публичную форму. В рабочем кабинете команда ведёт журнал записей, планирует смены и принимает оплаты.

Владелец управляет филиалами, командой и каталогом услуг, настраивает форму онлайн-записи и подключает платежи. В отдельной панели администратор Ritmica создаёт организации и управляет поддоменами, модулями и интеграциями платформы.

Серверная часть, интерфейсы кабинетов и публичная запись находятся в одном репозитории. Версии Elixir и Erlang/OTP зафиксированы в [.tool-versions](.tool-versions), зависимости — в [mix.lock](mix.lock).

[Документация проекта](docs/README.md) · [Материалы этапа разработки](development/README.md)

## Локальный запуск

Для загрузки фотофона, обложки и создания миниатюр сотрудников нужны команды ImageMagick `identify`, `convert` и GNU `timeout`. Они входят в образ приложения.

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

Из корня проекта выполните `./scripts/demo.sh`. Нужны Docker, Elixir и Erlang версий из `.tool-versions`, Hex, Rebar и `flock`. Скрипт запускает PostgreSQL 17 в контейнере `ritmica-demo-postgres`, применяет миграции и открывает кабинет на `127.0.0.1:4000`. В демо есть две студии, персональные услуги, групповой пилатес и йога, смены, клиенты, визиты, абонемент и сертификат. В журнале на следующий день после заполнения видны готовые записи в филиале «Студия на Петроградской».

В переключателе владельца доступны «Ритмика · Демо» и Sorella Space. При первом запуске `./scripts/demo.sh` (в том числе с уже существующим демотомом) каждая организация получает портреты команды, фотографии услуг и обложку в редакторе формы записи. В каждом филиале есть индивидуальные и групповые занятия, клиенты, абонемент и сертификат. Для отчётов создаются визиты за предыдущие 30 дней с оплатами, отменами и неявками, для журнала — записи на день заполнения и следующую неделю. Повторный запуск сохраняет ручные изменения и исходные даты примеров.

У всех пяти демонстрационных аккаунтов один пароль — `Ritmica-Demo-2026!`. При запуске скрипт восстанавливает пароль владельца организации и администратора Ritmica. Изменённые почта и пароль сотрудников сохраняются между запусками.

| Роль | Почта |
| --- | --- |
| Владелец организации | `studio.owner@example.test` |
| Управляющий Петроградской | `admin@example.test` |
| Тренер двух филиалов | `trainer@example.test` |
| Мастер Петроградской | `master@example.test` |
| Администратор Ritmica | `owner@example.test` |

- [Рабочий вход](http://127.0.0.1:4000/admin/sign-in) для владельца, управляющего, тренера и мастера.
- [Служебный вход](http://127.0.0.1:4000/operator/sign-in) для администратора Ritmica. [Полномочия и хранение ролей](docs/modules/README.md#роли-и-область-доступа).
- [Гостевая запись](http://127.0.0.1:4000/public/ritmica-demo/form) открывается без входа.

Для проверки восстановления по телефону у демовладельца привязан номер `+1 202 555 0142`. Локальный SMS-код сохраняется в `tmp/demo-mail/owner-sms.txt`. В рабочем окружении восстановление использует только подтверждённый номер в `workplace_credentials.verified_recovery_phone` и платформенное подключение SMS Aero.

Локально работает один экземпляр Ritmica на порту `4000`. После изменений остановите текущий сервер через Ctrl+C и снова запустите `./scripts/demo.sh` на том же порту. База `ritmica_demo` сохраняется в Docker-томе `ritmica-demo-data` и используется при каждом запуске. Повторный запуск сохраняет внесённые изменения и не создаёт повторных записей. Автоматические тесты используют отдельную базу `ritmica_test`. Даты готовых визитов и занятий отсчитываются от заполнения демо.

При необходимости сохраните локальную копию базы в рабочей папке проекта.

```sh
(umask 077; docker exec ritmica-demo-postgres pg_dump -U postgres -Fc ritmica_demo > tmp/ritmica-demo.dump)
```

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
