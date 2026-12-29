# Выбор инструкций

Начни с [обязательных правил](../AGENTS.md) и карточки своей очереди. Выбери строку по действию, затем добавь документы для затронутых путей. При изменении списка файлов повтори выбор. Открывай документы явно, метаданные их не загружают. При изменении соглашения обнови источник в том же PR.

Для чтения, команды или доставки начни с [короткого маршрута и вопросов ревью](review.md). Затем добавь правила путей из таблицы.

| Задача или путь | Что открыть по порядку | Что проверить |
| --- | --- | --- |
| Документация, новый отчёт, перенос материалов | [Правила документации](../docs/contributing.md) → [Справочник](../docs/README.md) → [Очереди](../development/README.md) | Ссылки, якоря, пути в командах, тестах и скриптах |
| Выполни ТЗ онлайн-записи по локациям | [Действующее ТЗ «Онлайн-запись по локациям»](../docs/specs/location-online-booking-spec.md) → [ТЗ первой поставки](../docs/specs/booking-page-spec.md) в применимой части → правила затронутых путей. При расхождениях приоритет у нового ТЗ. Прежняя очередь этапов не запускается | Все [37 критериев приёмки](../docs/specs/location-online-booking-spec.md#acceptance), включая регрессию единого сайдбара и совместимость действующих публичных путей |
| Этап N визуальной доработки Ritmica | [Очередь и карточка](../development/ui-refinement/README.md) → [ТЗ](../docs/specs/ui-refinement-spec.md) → [Аудит](../development/reports/ui-refinement-audit.md) → [Визуальные правила](../docs/rules/visual/README.md) → [Веб](web.md) | Только UI выбранного этапа, замеры, регрессии и передача |
| Этап N онлайн-записи Ritmica | [Очередь и карточки](../development/booking-page/README.md) → [ТЗ](../docs/specs/booking-page-spec.md) → [Макеты](../development/design/README.md) | Сценарии §10 выбранного этапа и правила затронутых путей |
| Этап N или задача N.M масштабирования Ritmica | [Очередь и статусы](../development/schedule-reads/README.md#plan) → [Общее ТЗ](../docs/specs/schedule-reads-spec.md#stages) → выбранная карточка и профильные документы | Подтвердить входы, выполнить только указанный объём, приложить [отчёт](../development/schedule-reads/README.md#result) |
| Журнал, занятия, запись или изменение влияющих на них фактов, правил, прав и запросов | [Владельцы](../docs/modules/schedule-reads.md) → [Нужный раздел ТЗ](../docs/specs/schedule-reads-spec.md#contracts) → [Проверка влияния](../docs/engineering/schedule-checks.md#change-review) | Общий день Master и Pro, зависимости старого и нового положения, доступ после изменения, число запросов и актуальность при остановленной очереди |
| Интеграции, API, диагностика | [Каталог поставщиков](../docs/integrations/README.md) → [Охват компаний](../docs/operations/README.md#coverage) → [Доступ](security.md) | Владелец подключения, фактическое состояние, повторы и ошибки |
| Изменение интерфейса | [Визуальные правила](../docs/rules/visual/README.md) → [Веб](web.md) | Выбрать правила компонента до изменения, проверить клавиатуру и две ширины |
| Повторная публикация формы | [Архитектура](architecture.md) → [Домен](domain.md) → [Тесты](testing.md) | Прежний URL после смены адреса |
| Доступ к фото сотрудника | [Доступ](security.md) → [Данные](data-and-migrations.md) → [Веб](web.md) | Чужая компания, публичное предложение, 404 и браузер |
| Редактор описания | [Веб](web.md) → [Окружение](environment.md) → [Тесты](testing.md) | Сборка, сохранение и фокус |
| Публичная операция, зависимости, mix.exs, lib/mix | [Архитектура](architecture.md) | Владелец и граф вызовов |
| lib/ritmica, операции и фоновые задачи | [Архитектура](architecture.md) → [Домен](domain.md) → [Данные](data-and-migrations.md) | Повтор, откат и изоляция |
| Repo, Ecto, priv/repo, priv/organization_storage | [Данные](data-and-migrations.md) | Создание и обновление схем |
| Права, токены, медиа, маршруты | [Доступ](security.md) | Отказ на каждом входе |
| lib/ritmica_web, HEEx, assets, priv/static | [Веб](web.md) → [Окружение](environment.md) | Клавиатура и две ширины |
| test, scripts/test_groups.exs, .github/workflows | [Тесты](testing.md) → [CI](../docs/engineering/ci.md) | Матрица групп |
| config, Dockerfile, Mix release, scripts/demo.sh | [Окружение](environment.md) | Готовность нужной среды |
| Проверка модульности | [Архитектура](architecture.md) → [Карта](../docs/modules/README.md) → [Приёмка](../development/modularity/12-report.md) | Сверить владельцев таблиц и API, проверить отказы, ноль исключений и ноль циклов xref на текущем SHA |
| Приёмка релиза и возврат | [Границы](architecture.md) → [Схемы](data-and-migrations.md) → [Проверки](testing.md) → [Репетиция](../docs/engineering/ci.md#репетиция-возврата) | SHA, оба образа, чтение двух студий и готовность |

Для кода заверши маршрут [проверками](testing.md). Для документации сверь ссылки и пройди изменённые маршруты по [примерам приёмки](../development/modularity/01-report.md).
Дополнительные источники — [справочник ТЗ](../docs/README.md), [формы и диалоги](../docs/rules/visual/forms.md), [ТЗ модульности](https://app.notion.com/p/43a31ec95e44815fbc7fd4529df7c0ae).
