# Этап 2. Установка Relix и проверка контрактов

[ТЗ](../../../docs/specs/relations-spec.md#stage-2) · [очередь](../../relations/README.md) · [предыдущий этап](stage-01.md) · [PR 15](https://github.com/ShafranovKirill/Ritmica/pull/15)

31.12.2026. Чистая ветка codex/relix-adoption от 1f889981. Elixir 1.19.5, OTP 28.4.2, Ubuntu 24.04, PostgreSQL 17 только для групп приложения. [Relix v0.1.0](https://github.com/ShafranovKirill/relix/commit/f9bc00f6542f92cb56b8dc45799107b740d3e5e2), Git SHA f9bc00f6542f92cb56b8dc45799107b740d3e5e2. SHA-256 [mix.lock](../../../mix.lock) равен `50da1c3453e9fd618096e4c1a79f673b5ac3edb51524092db7720487339a42d5`.

## Что проверяем

- [Сборка](../../../.github/workflows/backend.yml) в чистых dev, test и prod дважды вызывает `mix deps.get --check-locked`, сверяет SHA checkout, неизменность lock и запускает `mix compile --warnings-as-errors`. [Dockerfile](../../../Dockerfile) устанавливает Git и сертификаты в demo и build. В конечный образ переходит release.
- [Тестовые поставщики](../../../test/support/relix_fixture.ex) доступны только в test. Начальные версии вопросов sample.members и links.links равны 1. [Конфигурация](../../../mix.exs) отделяет оба реестра от рабочих. Для каждого `mix relations --registry NAME`, `--entity team`, `--graph`, два `--write`, побайтовый cmp Markdown и JSON, `--check --base` с первой копией. Результаты фикстур остаются в _build/test. Рабочие манифесты появятся на этапе 4.
- [Контракты](../../../test/foundation/relix_test.exs) выполняются также через `mix run --no-start` без БД. Проверяются самостоятельное добавление вопроса, несовместимая инверсия, охват поставщиков, запрет действий, нормализация, пределы, ручная правка, удаление и несовместимое изменение. Независимый эталон отличает потерю цели и перестановку групп при допустимой структуре ответа.
- [Курсор Core](../../../lib/ritmica/relation_cursor.ex) использует Phoenix.Token с отдельной солью и сроком 15 минут. Веб-процесс берёт ключ из SECRET_KEY_BASE. Без ключа адаптер возвращает unavailable. Владелец заново строит cursor_scope с actor, company, permissions и channel и проверяет доступ. Полная позиция включает привязку Relix, источник и значения сортировки. Проверяются одинаковые имена, последняя страница, истечение, подмена, отзыв прав, смена режима и новая ревизия при том же времени.

## Границы и возврат

[Перечень 19 владельцев](stage-01.md) сохраняется. Переключено 0 предметных операций. Данные, права, расписание, чтения Master и Pro, команды, эффекты и старые курсоры CRM не изменялись. Для возврата собрать приложение и lock из 1f889981. Миграций нет. До реализации независимой ревизии и заполнения старых снимков нужно согласовать изменение хранения CRM. Следующий шаг — [поставщики A, S, P, C](../../../docs/specs/relations-spec.md#stage-3).

## Результаты Actions

[Первый запуск bf86edcc](https://github.com/ShafranovKirill/Ritmica/actions/runs/53015814256/job/164156610625) выявил ошибку фикстуры. Удаление последнего вопроса оставляло недопустимый пустой JSON-реестр. Теперь сравниваются два корректных манифеста, в которых исчез один из двух ключей. Добавленный вопрос вызывается через скомпилированный публичным макросом реестр.

[Проверенный код fbba5e44](https://github.com/ShafranovKirill/Ritmica/actions/runs/53016143948). Следующие проверки завершились с кодом 0.

| Проверка | Результат |
| --- | --- |
| [dev и demo](https://github.com/ShafranovKirill/Ritmica/actions/runs/53016143948/job/164157904453), [prod](https://github.com/ShafranovKirill/Ritmica/actions/runs/53016143948/job/164157904650), [release](https://github.com/ShafranovKirill/Ritmica/actions/runs/53016143948/job/164157904269) | Оба прохода установки, сверка ревизии, компиляция, отсутствие тестовых модулей, сборка двух образов и проверка release |
| [test](https://github.com/ShafranovKirill/Ritmica/actions/runs/53016143948/job/164157904479) | Установка и компиляция, 7 тестов без ошибок, оба реестра, Markdown и JSON побайтно совпали, проверка с базой прошла |
| [Формат и компиляция](https://github.com/ShafranovKirill/Ritmica/actions/runs/53016143948/job/164157903968), [документация, границы и xref](https://github.com/ShafranovKirill/Ritmica/actions/runs/53016143948/job/164157904438) | 861 модуль, 11 920 связей, 0 исключений, 0 циклов |
| [Catalog](https://github.com/ShafranovKirill/Ritmica/actions/runs/53016143948/job/164158062031) | 122 теста без ошибок. RELATIONS_SMOKE=1, 19 сценариев при 1, 10 и 100, данные и бюджеты SQL прошли. Сравнение времени для этого этапа не проводилось. [Исходные серии](stage-01-old/README.md) |

Общий CI не прошёл. В [Growth](https://github.com/ShafranovKirill/Ritmica/actions/runs/53016143948/job/164158062023) повторились таймауты соединения 15 с в GrowthWorkplaceTest на строках 313 и 76, оба воспроизводились [до установки пакета](https://github.com/ShafranovKirill/Ritmica/actions/runs/53012819780/job/164146770934).

В [Foundation](https://github.com/ShafranovKirill/Ritmica/actions/runs/53016143948/job/164158062049) единственная ошибка из 108 тестов — branch_map_previews в BusinessAuditTest. В [Browser](https://github.com/ShafranovKirill/Ritmica/actions/runs/53016143948/job/164158061993) единственная ошибка из 17 — шапка Pro на ширине 360 px, workplace_test.exs:481. Обе зафиксированы [на этапе 1](stage-01.md). Эти проверки не отключались. Остальные группы успешны.
