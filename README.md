# Ritmica

Ritmica — веб-приложение для студий и сетей локаций. Клиенты записываются на услуги и занятия через публичную форму. В рабочем кабинете команда ведёт журнал записей, планирует смены и принимает оплаты.

Владелец управляет локациями, командой и каталогом услуг, настраивает форму онлайн-записи и подключает платежи. В отдельной панели администратор платформы создаёт компании и управляет поддоменами, модулями и интеграциями платформы.

В [едином кабинете](development/unified-workspace/README.md) рабочий локация задаёт контекст журнала и местных списков. В группе «Компания» доступны сводная аналитика, клиенты и реестр записей по отдельным правам. Назначение во все локации этих прав не даёт. Общие услуги, акции и типы продуктов редактируются из рабочих списков. Отключение в локации сохраняет историю и условия уже выданных продуктов. Перед переносом данных изучите [порядок сверки и ограничения](development/unified-workspace/06-acceptance-report.md).

Серверная часть, интерфейсы кабинетов и публичная запись находятся в одном репозитории. Версии Elixir и Erlang/OTP зафиксированы в [.tool-versions](.tool-versions), зависимости — в [mix.lock](mix.lock).

[Документация проекта](docs/README.md) · [Материалы этапа разработки](development/README.md)

[База знаний о клиентской записи](development/client-research/README.md) · [Визуальные референсы сайтов студий](development/client-research/visual.md)

[Итоги аудита Ritmica](development/harnexus-audit/summary.md) · [Очередь исправлений](development/harnexus-audit/backlog.md) · [Предложения UI/UX](development/harnexus-audit/ui-ux.md)

## Локальный запуск

Демонстрационное окружение описано в `compose.yaml`. Для запуска нужны Docker с Compose и OpenSSL для создания локальных учётных данных S3. Приложение, PostgreSQL, SeaweedFS и зависимости ImageMagick входят в контейнеры.

```sh
./scripts/demo.sh
docker compose ps
docker compose logs -f app
```

Скрипт один раз создаёт файл учётных данных `tmp/demo-s3.json` и при необходимости тома `ritmica-demo-data` и `ritmica-demo-media-data`, собирает образ, запускает Compose и ждёт завершения миграций, создания бакета, демозаполнения и проверки готовности приложения. Тома подключены как внешние, поэтому команда `docker compose down` останавливает окружение с сохранением данных.

Для разработки и запуска тестов на хосте установите Elixir и Erlang из `.tool-versions`, Hex, Rebar и ImageMagick. PostgreSQL доступен на `127.0.0.1:32768`, S3 API — на `127.0.0.1:32771`. Порты можно изменить переменными `RITMICA_DEMO_POSTGRES_PORT` и `RITMICA_DEMO_S3_PORT`. Внутри Compose приложение обращается к сервисам `postgres:5432` и `storage:8333`.

При переходе со старого демо, запущенного без Compose, сначала штатно остановите старый веб-процесс, затем удалите только его прежние контейнеры, сохранив тома и файл `tmp/demo-s3.json`.

```sh
docker stop ritmica-demo-postgres ritmica-demo-s3
docker rm ritmica-demo-postgres ritmica-demo-s3
./scripts/demo.sh
```

`GET /health/ready` на порту 4000 возвращает 200, когда PostgreSQL доступен и схема приложения и Oban установлена. При проблемах с подключением или схемой отвечает 503. Проверка готовности Compose также ждёт завершения демозаполнения.

## Демо для просмотра

Из корня проекта выполните `./scripts/demo.sh`. Compose запускает приложение в `ritmica-demo-app`, PostgreSQL 17 в `ritmica-demo-postgres` и приватное S3-хранилище SeaweedFS в `ritmica-demo-s3`, применяет миграции и открывает кабинет на `127.0.0.1:4000`. При первой установке на пустой базе создаются четыре рабочих кабинета.

| Вид | Кабинет | Вход владельца |
| --- | --- | --- |
| Компания | Ритмика · Движение | studio.owner@example.test |
| Компания | Sorella Space | sorella.owner@example.test |
| Мастер | Анна Соколова | master@example.test |
| Мастер | Павел Миронов | pavel.master@example.test |

Оператор выбирает вид при создании кабинета. Вид обязателен и сохраняется навсегда. В каждой компании два локации, сотрудники, смены, персональные и групповые занятия. У каждого мастера свой календарь с ручными окнами. Во всех четырёх кабинетах заполнены карточки контрагентов, профили с логотипами, адреса, ориентиры, галереи локаций и пространств, описания сотрудников, услуг и категорий, цены, клиентские записи, кассовые оплаты, абонементы и сертификаты. Опубликованы формы записи. Владелец «Ритмика · Движение» также может войти в Sorella Space.

[Вход администратора платформы](http://127.0.0.1:4000/admin/sign-in) — owner@example.test. [Вход в панель управления](http://127.0.0.1:4000/panel/sign-in) — по почте владельца из таблицы. Для проверки ролей в первой компании доступны администратор admin@example.test и исполнитель trainer@example.test. Начальный пароль демонстрационных аккаунтов — `Ritmica-Demo-2026!`.

Восстановление по телефону для studio.owner@example.test использует демономер +1 202 555 0142. Локальный SMS-код сохраняется в tmp/demo-mail/owner-sms.txt.

При запросе «запусти локально» применяйте следующий порядок.

1. Проверьте ветку и незакоммиченные изменения. Получите свежие данные Git через `git fetch origin` и запустите актуальную версию `origin/develop` в основной рабочей папке. Обновляйте её с сохранением текущей работы и без принудительного сброса.
2. Найдите все запущенные экземпляры Ritmica, в том числе из других рабочих копий. Остановите их штатно. Сервисы других проектов не трогайте.
3. Запустите только один экземпляр `./scripts/demo.sh` на `http://127.0.0.1:4000` с постоянной демонстрационной базой `ritmica_demo` в томе `ritmica-demo-data`. Скрипт применяет миграции и дополняет демо.
4. Проверьте `GET /health/ready`, откройте `http://127.0.0.1:4000/admin` во встроенном браузере, проверьте вход администратора платформы и наличие четырёх заполненных кабинетов (две компании и два мастера). В рабочем кабинете должны быть заполнены локации, пространства, фотографии, описания и расписание.
5. Передайте Кириллу ссылку на [вход администратора платформы](http://127.0.0.1:4000/admin/sign-in), логин `owner@example.test` и демонстрационный пароль `Ritmica-Demo-2026!`.

База сохраняется и используется при каждом запуске. Демозаполнение дополняет недостающие данные известных кабинетов, сохраняет заполненные поля и не дублирует записи при повторном запуске. Автоматические тесты используют отдельную базу `ritmica_test`.

При необходимости сохраните локальную копию базы в рабочей папке проекта.

```sh
(umask 077; docker exec ritmica-demo-postgres pg_dump -U postgres -Fc ritmica_demo > tmp/ritmica-demo.dump)
```

## Хранение фотографий сотрудников

Оригиналы до 10 МБ загружаются из браузера в приватный S3-бакет по подписанному запросу.
Фоновая очередь `media` сохраняет квадратные WebP-варианты employee_photo версии 1
(до 1200×1200 и 1 МБ для записи, до 160×160 и 30 КБ для кабинета).
Пресеты определены в `lib/ritmica/media/presets.ex`.
Существующие фотографии из PostgreSQL переносятся при запуске и ночью через
`Ritmica.Media.Backfill`. Поле профиля переключается на новый адрес после готовности всех вариантов.

`./scripts/demo.sh` автоматически поднимает локальный SeaweedFS с отдельным томом
`ritmica-demo-media-data` и локальными учётными данными в `tmp/demo-s3.json`.
Данные фотографий сохраняются между запусками.

Для рабочего окружения предварительно создайте приватный бакет и укажите следующие переменные.

| Переменная | Назначение |
|---|---|
| `RITMICA_S3_BUCKET` | Имя бакета |
| `AWS_REGION` | Регион AWS Signature V4 (по умолчанию `us-east-1`) |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | Учётные данные S3 |
| `AWS_SESSION_TOKEN` | Токен временных AWS-учётных данных, если используется |
| `RITMICA_S3_ENDPOINT` | S3 API для приложения, например `http://seaweedfs:8333` (по умолчанию региональный HTTPS endpoint AWS) |
| `RITMICA_S3_BROWSER_ENDPOINT` | HTTPS endpoint, доступный браузеру, если отличается |
| `RITMICA_S3_VIRTUAL_HOST` | `true` для адресации AWS через имя бакета в hostname, по умолчанию `false` (path-style) |

Разрешите CORS для адреса панели с методами `PUT`, `GET`, `HEAD` и заголовком `Content-Type`.
Сервисной учётной записи необходимы операции чтения, записи, копирования и удаления объектов.
Плановая очистка удаляет брошенные загрузки через сутки и устаревшие версии через неделю,
сохраняя общий исходник, пока он используется другими версиями.

## Локальные проверки

```sh
export POSTGRES_HOST=127.0.0.1 POSTGRES_PORT="${RITMICA_DEMO_POSTGRES_PORT:-32768}"
mix local.hex --force
mix local.rebar --force
mix deps.get --check-locked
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
