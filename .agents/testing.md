# Проверка изменений

Для изменений журнала и записи подбери [профильные проверки](../docs/engineering/schedule-checks.md#tests). Сравни стоимость до и после. Для доступности проверь общий результат Master и Pro при равных условиях и случай «любой специалист».

Подбери узкую проверку по [группам CI](../docs/engineering/ci.md). Запускай ExUnit на ritmica_test. Для публикации выполни `mix test test/channels/public_booking_forms_test.exs:14` и сверь возврат всего прежнего результата после смены адреса. Для описания выполни `mix test test/catalog/editor_fields_test.exs:26` и [браузерный сценарий](web.md). При изменении интерфейса обязательны обе ширины. Обычный mix test исключает browser, зависимости Chrome указаны в [workflow](../.github/workflows/backend.yml).

[DataCase](../test/support/data_case.ex) управляет владельцем SQL Sandbox. Для async-теста явно дай дочернему процессу доступ к соединению и дождись завершения до выхода. Для общей транзакции используй async: false. Не имитируй гонку на одном соединении. Образец независимых транзакций — [последнее место](../test/scheduling/concurrency_test.exs#L157).

Для кода выполни `mix format --check-formatted`, `MIX_ENV=test mix compile --warnings-as-errors`, целевые тесты и `git diff --check`. При изменении состава тестов сверь [карту](../test/support/ci_groups.ex) командой `elixir scripts/test_groups.exs matrix`. Для документации проверь ссылки, команды по исходникам и маршруты. Итоговая приёмка очереди требует полного CI.

Для сравнения журнала и дня используй [исходный профиль и условия стенда](../development/schedule-reads/03-report.md). В CI проверяй корректность и рост SQL через read_profile_test. Два процесса с независимыми пулами запускай отдельно от CI и компиляции. Не смешивай задержки Sandbox и нагрузки.

При повторе [итоговой приёмки](../development/schedule-reads/15-report.md) проверь всю группу foundation, включая классификацию служебных таблиц и передачу трассировки в фактическое задание Oban. Для двух образов сверь SHA и идентификаторы конфигураций с кандидатами до запуска rollout_images.sh. Имена stage11-old и stage11-new сами по себе не подтверждают версию.

Для [периода журнала](../development/schedule-reads/04-report.md) проверяй полный HTTP и подключение в сумме, смену даты отдельно. Запускай `MIX_ENV=test mix test test/scheduling/read_profile_test.exs --max-cases 1`. При изменении состава полей проверь редактор визита, длительность и буферы услуги, список на второй странице и смену прав. Не передавай контекст Access в LiveView.

Для [карточки и обновлений](../development/schedule-reads/05-report.md) добавь concurrency_test и day_overview_live_test из test/scheduling. Проверяй доставку после commit по пакету JournalRelay, откат, пропуск версии, чужую дату и отзыв прав. Отдельно запусти `TAB_LOAD=1 MIX_ENV=test mix test test/scheduling/read_profile_test.exs --max-cases 1` на изолированной базе для 1–200 вкладок. Ожидание общего соединения увеличивается только в этой пробе.

Для [дня Master и Pro](../development/schedule-reads/06-report.md) проверь master_pro_test, individual_booking_test и pro_personal_schedule_test. На изолированной базе используй `DAY_LOAD=1 PROFILE=1 MIX_ENV=test mix test test/scheduling/read_profile_test.exs --max-cases 1` для 50 исполнителей. Предел формы — 18 событий Repo. Не смешивай замер с нагрузкой вкладок.

Для [каталога и политик периода](../development/schedule-reads/07-report.md) проверь read_profile_test на 1, 30 и 35 услугах и совпадение week, time, matches, nearby с окнами журнала. Только BookingWeek вызывает Catalog.week_offers. На одноразовой ritmica_test отдельно и последовательно запускай catalog_test.exs и index_cost_test.exs из development/schedule-reads с --max-cases 1. Первая проба фиксирует данные вне Sandbox и временно останавливает ETS в своей тестовой VM. Вторая создаёт таблицы с WAL внутри откатываемой транзакции.

Для [фонового пересчёта](../development/schedule-reads/10-report.md) проверь обе схемы в availability_rebuild_test и отдельные транзакции в concurrency_test из test/scheduling. На одноразовой ritmica_test включи REBUILD_PEER=1 для проверки допуска с двух BEAM. Выполняй тесты с --max-cases 1. До этапа 11.3 не используй результат v2 в пользовательском ответе.

Для [переключения чтения](../development/schedule-reads/11-report.md) запусти test/scheduling/availability_read_test.exs с --max-cases 1. Проверь сценарии с одним снимком, отказ версии, пропущенный сигнал, смену поколения и открытую вкладку. На изолированном стенде по очереди запускай `ROLLOUT=direct bash development/schedule-reads/load.sh`, затем shadow и pilot. При расхождении останови включение по [инструкции](../docs/operations/schedule-reads.md). Конфигурацию демо и production не меняй.

Для [ночных отчётов](../development/schedule-reads/13-report.md) запусти test/growth/report_cards_test.exs. На отдельной ritmica_test повтори `MIX_ENV=test mix test development/schedule-reads/nightly_profile_test.exs --max-cases 1` без другой нагрузки. Проверь назначенную границу до раздачи, совместимость зоны и версии, восстановление обеих зон и совпадение карточки с Excel. При изменении формул увеличь версию снимка.
