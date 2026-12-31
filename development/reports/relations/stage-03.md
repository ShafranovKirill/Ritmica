# Этап 3. Поставщики каталога, пространств и сегментов

[ТЗ](../../../docs/specs/relations-spec.md#stage-3) · [очередь](../../relations/README.md) · [инвентаризация](stage-01.md) · [контракты](stage-02.md) · [PR 15](https://github.com/ShafranovKirill/Ritmica/pull/15)

31.12.2026. Чистое дерево codex/relix-adoption от [a7442c63](https://github.com/ShafranovKirill/Ritmica/actions/runs/53017475551). Relix v0.1.0 [f9bc00f6](https://github.com/ShafranovKirill/relix/commit/f9bc00f6542f92cb56b8dc45799107b740d3e5e2), Elixir 1.19.5, OTP 28.4.2, PostgreSQL 17, Ubuntu 24.04. Вариант stage-03 проверяет предметные вопросы через три RelationDirectory. Штатные потребители, включая W1–W5, используют прежние входы. Переключено 0 групп. Данные расписания и зависимости Master/Pro не меняются.

## Вопросы версии 1

| Сценарий и потребитель | Реестр и ключи | Действия и проверка |
| --- | --- | --- |
| A1/A3, карты сети | [catalog](../../../lib/ritmica/catalog/relations.ex) service_assignments, performer_assignments | grouped по одной компании, составная цель из двух bigint. Одна выборка всех активных пар без предварительной загрузки ID. Раздельные network_catalog и manage. |
| A2/A4, карточки локации | catalog location_services, location_performers | page по имени и ID. Общие с прежними запросами [предикаты](../../../lib/ritmica/catalog/service_read.ex), branch_settings и catalog, include_dismissed. |
| S1–S3, редактор услуги | [spaces](../../../lib/ritmica/spaces/relations.ex) network_spaces, location_spaces, network_explicit_services, explicit_services, compatible_spaces | page и batch. Проверка всех локаций до выдачи. Совместимость по активным назначениям, причина rule в режиме всех услуг, direct для выбранных, mixed для целого вопроса. Варианты редактора и явные ID проверяются отдельно. |
| P1/P2, размещения | catalog service_placements, local_placements, service_performers | page. Общий JOIN проверяет право на сотрудников. В проекции размещения нет списка людей. Уникальность человека по ID во всей сети. |
| P3, условия | catalog location_offerings | page по ID предложения с ценой, валютой, ID услуги и исполнителя. |
| C1, список | [crm](../../../lib/ritmica/crm/relations.ex) company_segments | page по имени и ID. Одна групповая агрегация, отсутствие ключа count сохраняется. |
| C2–C4, состав | crm segment_customers, segment_customers_newest, segment_customers_by_name | page и count по общей выборке. ID вверх, ID вниз или имя и ID. Поиск сужает matched, полный total соответствует запросу без фильтра. Старый after_id остаётся у прежнего входа. |

[Каталог и пространства](../../../test/catalog/relations_test.exs) · [CRM](../../../test/growth/relations_test.exs) · [версия и конкуренция](../../../test/growth/segment_revision_test.exs). Старые ответы проверяются рядом с ожидаемыми ID, ценами, полями, причинами и отказами. Входы для изменения связей не объявлены. Между вопросами разной семантики нет inverse.

Экранные пределы 30/100, группа 20, до 100 источников и 2000 элементов. Строка 4096 байт, токен 8192. Для служебного grouped отдельный предел 1 000 000 пар на компанию. Это техническая защита нового вызова с отказом при превышении. До переключения A на этапе 5 нужно доказать вместимость или проверить уже выбранные пары порциями, не вводя ограничения прежнего входа. Нельзя заменить полный ответ одной страницей. Сборку полных карточек и переключение оставляем этапам 4–8.

## Снимки и возврат

Кирилл согласовал nullable UUID и миграцию прежних снимков в сессии этапа 3. [Миграция](../../../priv/repo/migrations/20261231000200_segment_revisions.exs) добавляет snapshot_revision в public и отдельные схемы начиная с v23, включая новые компании. Она заполняет только рассчитанные снимки. Под блокировкой ALTER техническое заполнение не создаёт пользовательских событий. Триггер при записи calculated_at присваивает новый UUID даже при том же времени, сброс в NULL возвращает живое правило. [Пересчёт](../../../lib/ritmica/crm/segments.ex) принудительно записывает поле в той же транзакции, что и замена состава. Читатель удерживает FOR SHARE до получения результата. Выключенный сегмент даёт not_found, прежний вход сохраняет пустую выдачу.

Для возврата приложения к a7442c63 оставить совместимое расширение и триггер. Прежний код также пишет calculated_at. Обратная миграция проверяется только на одноразовой БД после возврата кода. Она удаляет UUID, последующая установка создаёт новые значения. Продолжения прежних снимков будут недействительны. Production не изменялась.

## Планы PostgreSQL

[Actions 6e168e0f](https://github.com/ShafranovKirill/Ritmica/actions/runs/53018568007) · [сценарий](batch.sql). На временной таблице 53 003 строки, в крупнейшей группе 50 000, первые 30 000 скрыты. Каждая седьмая группа пуста после проверки видимости. Для 20 элементов и дополнительной строки EXCEPT ALL в обе стороны не дал расхождений.

| Источники и оба плана | WindowAgg, мс | LATERAL, мс |
| --- | ---: | ---: |
| [1](stage-03-plans/1.txt) | 3.142 | 1.235 |
| [10](stage-03-plans/10.txt) | 3.114 | 1.246 |
| [100](stage-03-plans/100.txt) | 3.694 | 1.849 |

LATERAL ограничивает индексное чтение внутри группы. WindowAgg обрабатывает также длинный хвост. Оба варианта должны пройти скрытое начало. Это единичные планы синтетического запроса. Для экранов p50/p95 новой реализации пока отсутствуют. [Исходные серии](stage-01-old/README.md) сохраняются, парные серии нужны до переключения.

## Проверки

- [Стенд e823811b](https://github.com/ShafranovKirill/Ritmica/actions/runs/53020136215) прошёл. В Actions выполнены scripts/db_schema.sh и scripts/db_schema.sh --check, три серии по 57 строк, контроль SQL и планы. Проверенный [снимок](../../../docs/engineering/database/schema.json) содержит два новых поля и три триггера. В [общем CI](https://github.com/ShafranovKirill/Ritmica/actions/runs/53020141677) до получения артефакта foundation обнаружила прежний снимок, catalog прошёл 127 тестов. В Growth при параллельном создании схем возникли взаимные блокировки, поэтому новые фикстуры обновлены для последовательного выполнения. Также воспроизвёлся прежний таймаут GrowthWorkplaceTest:313.
- [Этап 2](stage-02.md) проверил тестовые манифесты. Сверка рабочих реестров и подключение измерителя в CI относятся к этапу 4. Исходные сбои [foundation и browser](https://github.com/ShafranovKirill/Ritmica/actions/runs/52987556176) и [таймауты Growth](https://github.com/ShafranovKirill/Ritmica/actions/runs/53012819780/job/164146770934) учитываются отдельно.

### Итог этапа 3

[Проверенный код bbc4748c](https://github.com/ShafranovKirill/Ritmica/actions/runs/53020929895). Условия выхода этапа 3 выполнены. Чтения A/S/P/C сверены в тестах через Relix без переключения W. На этапе 4 подключить тестовые адаптеры и провести парные измерения до включения групп.

| Команды в Actions | Результат |
| --- | --- |
| [mix format --check-formatted, компиляция с --warnings-as-errors и документация](https://github.com/ShafranovKirill/Ritmica/actions/runs/53020929895/job/164173909953) | 0 |
| [scripts/boundaries.exs, mix xref graph --format cycles --fail-above 0](https://github.com/ShafranovKirill/Ritmica/actions/runs/53020929895/job/164173909777) | 0, циклов нет |
| Холодные dev/test/prod, контракты Relix без БД, сверка тестовых манифестов, demo и release | 0 |
| [RELATIONS_SMOKE=1 mix run development/reports/relations/profile.exs и catalog](https://github.com/ShafranovKirill/Ritmica/actions/runs/53020929895/job/164174083490) | 0, все 57 бюджетов и 129 тестов, включая 7 новых. Подтверждены одна выборка пар, постоянное число SQL для совместимости при 1/10/100, скрытая причина, отказы и продолжение. |
| [growth](https://github.com/ShafranovKirill/Ritmica/actions/runs/53020929895/job/164174083355) | 87 из 89. Все 6 новых прошли, включая обновление двух схем, новую компанию, возврат, конкуренцию на независимых соединениях с pg_blocking_pids, три порядка и смену ревизии. Блокировки фикстур не повторились. Два прежних таймаута GrowthWorkplaceTest 313/76. |
| [foundation](https://github.com/ShafranovKirill/Ritmica/actions/runs/53020929895/job/164174083428) и [browser](https://github.com/ShafranovKirill/Ritmica/actions/runs/53020929895/job/164174083425) | scripts/db_schema.sh --check прошёл. В каждой группе по одной прежней ошибке, соответственно BusinessAuditTest branch_map_previews и workplace_test.exs:481 pro 360 false false actions. |
| Остальные группы, включая [scheduling](https://github.com/ShafranovKirill/Ritmica/actions/runs/53020929895/job/164174083469) | 0 |

Общий CI красный из-за четырёх ранее зафиксированных сбоев. Локально выполнены только редактирование, форматирование и проверка diff. Тесты, замеры, генерация и проверка схемы выполнялись в GitHub Actions. Изменения Relix не потребовались.
