# Этап 13. Единый путь Relix

[ТЗ](../../../docs/specs/relations-spec.md#final) · [очередь](../../relations/README.md) · [PR 15](https://github.com/ShafranovKirill/Ritmica/pull/15) · [граф и справочники](../../../docs/modules/relations/README.md)

01.01.2027. Вход — чистая codex/relix-adoption, 0380825e0a790a1858e277689a56ea15f2f776ed. [Приёмка этапа 12](https://github.com/ShafranovKirill/Ritmica/actions/runs/53082409888) и [Backend](https://github.com/ShafranovKirill/Ritmica/actions/runs/53082416140). Версия Relix v0.1.0, f9bc00f6542f92cb56b8dc45799107b740d3e5e2. Пакет, данные, миграции и внешние фасады на этом этапе сохранены.

## Владельцы

[Операции](stage-13-operations.tsv) связывают вопрос, действие, профиль потребителя, определение, отрицательный тест и бюджет. Все вопросы v1, переходов версий нет. [Вызовы](calls.tsv) и [таблицы](tables.tsv) пересобраны в CI через [inventory.py](inventory.py). 1380 строк экспортов и 121 таблица. Единица подсчёта операций — ключ с действием, потребителей — уникальное имя consumer внутри владельца. Одно имя может обслуживать несколько экранов. Для конкретных вызовов см. [инвентаризацию](stage-01.md) и отчёты по направлениям ниже. Статические ссылки сами по себе не доказывают выполнение маршрута.

| Владелец | Ключи | Операции | Профили потребителей |
|---|---:|---:|---:|
| Core | 0 | 0 | 0 |
| Access | 6 | 6 | 6 |
| Delivery | 11 | 11 | 11 |
| Identity | 10 | 10 | 10 |
| Organizations | 8 | 13 | 4 |
| Catalog | 17 | 19 | 17 |
| Customers | 10 | 10 | 10 |
| VisitData | 7 | 7 | 7 |
| Money | 21 | 21 | 21 |
| Visits | 46 | 46 | 45 |
| Setup | 6 | 6 | 6 |
| Publication | 10 | 10 | 10 |
| Public | 4 | 4 | 4 |
| Growth | 15 | 18 | 13 |
| Reports | 7 | 7 | 7 |
| Operations | 1 | 1 | 1 |
| Web | 0 | 0 | 0 |
| Bootstrap | 0 | 0 | 0 |
| Mix | 0 | 0 | 0 |
| Всего | 179 | 189 | 172 |

После удаления веток выбора остались 189 из 189 зарегистрированных операций и 172 из 172 профилей. Для динамических входов сверены [реестр аудита](../../../lib/ritmica/audit/registry.ex), [отмена услуги](../../../lib/ritmica/undo_service.ex), [отмена локации](../../../lib/ritmica/organizations/undo_profile.ex), [хранилище](../../../lib/ritmica/media/storage.ex) и [служебные входы](stage-12.md). SQL фасетов выбирает варианты фильтра по разрешённому маршруту. Поиск JSON-ссылок под блокировками при отмене защищает удаление от зависимостей, наружу состав не выдаётся. Выбор адаптера хранения обслуживает транспорт. Core предоставляет курсор и одноразовую проекцию, Web вызывает фасады, Bootstrap запускает приложение, Mix собирает справочники.

## Парные измерения до очистки

[Первая серия](https://github.com/ShafranovKirill/Ritmica/actions/runs/53083410135) на cc5ad748 остановилась на D4. Сравнение требовало одинакового числа запросов даже при объединении двух выборок. В [первом](stage-13-initial/pairs/first/delta.md) и [обратном](stage-13-initial/pairs/reverse/delta.md) блоках при N=100 p95 вырос на 18,2% и 13,2%. [Оптимизация группировки](stage-13-control/people/README.md) на [f6bdbd61](https://github.com/ShafranovKirill/Ritmica/actions/runs/53085133110) сохранила проблему. В [каталоге](stage-13-control/catalog/README.md) также выросли S3 и C1 вместе со временем БД.

[Три запуска 1bb1e9fa](https://github.com/ShafranovKirill/Ritmica/actions/runs/53087254775) с запретом записи для команды. [Первый](stage-13-repeat/people/README.md), [второй](stage-13-last/people/README.md) и [третий](stage-13-confirm/people/README.md) подтвердили улучшение D4. Отклонения A1, G1, P3, D3, A4 и G2 менялись между запусками. D5 при N=100 превысил порог дважды. Для списка членств применён тот же [Access.read_team](../../../lib/ritmica/access.ex). Он сохраняет проверку manage, блокировки маршрута и членства и запрещает запись через Repo. Три обращения для установки инициатора записи и восстановления контекста исключены только из этих чтений. Команды сохраняют аудит.

[Последняя версия с обоими путями](https://github.com/ShafranovKirill/Ritmica/actions/runs/53092594288) — e20554cabc97717b91407d3c626e7c1f7c50dc51. На одной фикстуре отдельные процессы последовательно выполняли полные круги AB BA AB и BA AB BA. Старый вариант отключал все группы. Новый использовал A+S+P+C+D+V+M+G. В каждом наборе сохранены JSON, операции, планы и обе серии. Ни одна из 150 строк не превысила критерий подтверждения в этом прогоне. Это не гарантия ускорения на другом стенде.

| Направления и фасады | Парные ряды | Результат |
|---|---|---|
| [A](stage-05.md), [S](stage-06.md), [P и W](stage-07.md), [C](stage-08.md) | [57 строк](stage-13-accepted/catalog/README.md) | SQL и строки сохранены |
| [D](stage-09.md) | [27 строк](stage-13-accepted/people/README.md) | D4 11 → 7 SQL и 305 → 303 строки при N=100, D5 8 → 5 и 105 → 103 |
| [V](stage-10.md) | [21 строка](stage-13-accepted/visits/README.md) | SQL и строки сохранены |
| [M](stage-11.md) | [15 строк](stage-13-accepted/money/README.md) | M2 24 → 19, M3 29 → 28, M4 14 → 13 SQL |
| [G](stage-12.md) | [30 строк](stage-13-accepted/service/README.md) | SQL и строки сохранены |

## Эффекты и отказы

- [Назначения](../../../test/catalog/assignment_transition_test.exs) и [пространства](../../../test/catalog/service_spaces_test.exs) проверяют повторное подтверждение, блокировки, один аудит отзыва и сохранение состояния при ошибке редактора.
- [CRM](../../../test/growth/relations_test.exs) проверяет живой и сохранённый состав, продолжение и смену ревизии. [Приглашение](../../../test/foundation/people_relations_test.exs) проверяет выпуск, принятие, отказ второго принятия и отзыв с тремя событиями в каждом независимом запуске.
- [Визит](../../../test/scheduling/visit_relations_test.exs) проверяет три попытки, включая повтор и конфликт, одну запись и одно подтверждение. [Оплата](../../../test/payments/money_relations_test.exs) сначала отменяет транзакцию с нулём строк, затем проводит платёж и два повтора с одной попыткой в БД, долей, чеком и проводкой.
- [Кампания](../../../test/growth/service_relations_test.exs) проходит два вызова обработки с одной попыткой местного адаптера и терминальным неизвестным исходом. Реальной отправки нет.

## Итог на очищенном коде

[05f6eb3db582abebf805fe932367d321508b2745](https://github.com/ShafranovKirill/Ritmica/commit/05f6eb3db582abebf805fe932367d321508b2745) · [Actions](https://github.com/ShafranovKirill/Ritmica/actions/runs/53095922107) · [команды](../../../.github/workflows/relations.yml) · [измеритель](profile.exs). Elixir 1.19.5, OTP 28.4.2, PostgreSQL 17.12, четыре планировщика. Только GitHub Actions, Sandbox ritmica_test, местный адаптер. Три независимых запуска каждой матрицы, N=1/10/100, пять прогревов, 40 измерений. Для каждого вызова наблюдатель проверяет фактические ключи. Рядом с after-1…3.json лежат счётчики операций без клиентских данных и планы SELECT.

| Набор | Сравнение с исходной серией | С последним принятым путём | Итоговые p50, p95, SQL, строки, БД, очередь и декодирование |
|---|---|---|---|
| Каталог и CRM | [d460d890](stage-13-final/catalog/stage-01-old.md) | [57 строк](stage-13-final/catalog/first.md) | [Ряды](stage-13-final/catalog/metrics.md) |
| people-v1 | [Этап 9](stage-13-final/people/stage-09-old.md) | [27 строк](stage-13-final/people/first.md) | [Ряды](stage-13-final/people/metrics.md) |
| visits-v1 | [Этап 10](stage-13-final/visits/stage-10-old.md) | [21 строка](stage-13-final/visits/first.md) | [Ряды](stage-13-final/visits/metrics.md) |
| money-v1 | [Этап 11](stage-13-final/money/stage-11-old.md) | [15 строк](stage-13-final/money/first.md) | [Ряды](stage-13-final/money/metrics.md) |
| service-v1 | [Этап 12](stage-13-final/service/stage-12-old.md) | [30 строк](stage-13-final/service/first.md) | [Ряды](stage-13-final/service/metrics.md) |

Сопоставимые сравнения завершились с кодом 0 для всех 150 строк относительно обеих баз. У [исторического before](stage-13-final/catalog/history.md) PostgreSQL 17.11 и 16 планировщиков. Сравнение отклонено с кодом 1, отдельная сводка с кодом 0. Для N=100 W3 сохранил 66 SQL и 742 строки, W5 — 57 и 533. C2–4 в before имели 11 SQL и 28 строк, уже [на этапе 1](stage-01-old/README.md) было 12 и 48. Итог совпадает с этапом 1. Разницу времени разных раннеров нельзя приписать Relix.

[Отрицательные и профильные тесты](https://github.com/ShafranovKirill/Ritmica/actions/runs/53095922107/job/164417763051) — 43, ошибок 0. [Чистые сборки demo и release, возврат](https://github.com/ShafranovKirill/Ritmica/actions/runs/53095922107/job/164417762830) — код 0. [SHA и digest конфигураций](stage-13-final/rollback.txt) относятся к локальным образам CI. Для всех потребителей точка возврата — приложение e20554ca с его lock-файлом. По [инструкции возврата](../../../docs/engineering/ci.md#репетиция-возврата) остановить приём изменений и воркеры, вернуть совместимый образ и конфигурацию, проверить готовность, маршруты и чтение обеих студий. Миграции и данные сохраняются. Публикация образов и развёртывание не выполнялись.

[Полный Backend](https://github.com/ShafranovKirill/Ritmica/actions/runs/53095926907) — код 1. Прошли формат, компиляция, холодные сборки, манифесты, повторная генерация, границы, отсутствие циклов и семь предметных групп. [Foundation](https://github.com/ShafranovKirill/Ritmica/actions/runs/53095926907/job/164417999556) — BusinessAuditTest:5, branch_map_previews. [Browser](https://github.com/ShafranovKirill/Ritmica/actions/runs/53095926907/job/164417999598) — WorkplaceTest:481, pro 360 false false actions. Обе ошибки есть [до внедрения](https://github.com/ShafranovKirill/Ritmica/actions/runs/52987556176). Дополнительно в первом запуске PublicBookingTest:7 не дождался фокуса ссылки «Профиль компании» за 5 секунд.

[Повтор browser на том же SHA](https://github.com/ShafranovKirill/Ritmica/actions/runs/53095926907/job/164420593615) — 16 из 17 прошли. Таймаут фокуса не повторился. Осталась только ошибка шапки журнала. Исходные два падения учтены отдельно по правилам этапа 1. До слияния отдельно разобрать классификацию таблицы и геометрию шапки. Проверки не отключались, PR остаётся черновиком.
