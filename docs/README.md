# Документация Ritmica

Начните с задачи в таблице. Для изменения кода сначала откройте [правила проекта](../AGENTS.md) и [маршрут агента](../.agents/00-index.md). Если в запросе указан номер этапа, найдите его [в очереди разработки](../development/README.md).

| Задача | Первый документ | Что проверить дальше |
| --- | --- | --- |
| Доработать визуал без изменения UX | [ТЗ по UI](specs/ui-refinement-spec.md) | [Аудит](../development/reports/ui-refinement-audit.md) · [8 этапов](../development/ui-refinement/README.md) |
| Обновить UX и UI рабочего кабинета | [ТЗ и 12 этапов](specs/cabinet-ux-spec.md#stages) | [Приёмка и снимки Ritmica](../development/reports/cabinet-ux/README.md) |
| Запустить демо, подготовить окружение или выпустить сборку | [Запуск и эксплуатация](operations/runbook.md) | [CI, миграции и возврат](engineering/ci.md) |
| Разобраться в продукте и подключить бизнес | [Требования и границы продукта](product/README.md) | [Подключение компании](product/client-onboarding.md) |
| Найти правила конкретного экрана или операции | [Указатель ТЗ](specs/README.md) | [Карточки и приёмка](../development/README.md) |
| Выбрать модуль, найти владельца данных | [Карта модулей](modules/README.md) | [Схемы и изоляция компаний](engineering/organization-schemas.md) |
| Найти требования к масштабированию и сопровождению | [Общее ТЗ](specs/schedule-reads-spec.md#stages) | [Очередь этапов](../development/schedule-reads/README.md#plan) · [Исследование](../development/research-notes/kyop-athena.md) |
| Изменить журнал, свободное время или запись Master и Pro | [Единый дневной сценарий](specs/schedule-reads-spec.md#contracts) | [Модули](modules/schedule-reads.md) · [Что проверить при правке](engineering/schedule-checks.md#change-review) |
| Настроить поставщика или разобрать ошибку API | [Справочники интеграций](integrations/README.md) | [Почта и каналы доставки](operations/README.md) |
| Выбрать тесты и проверить сборку | [Инженерный справочник](engineering/README.md) | [Тесты административной части](specs/admin-test-spec.md) |
| Обновить документы, переместить файл или разобрать старые материалы | [Правила документации](contributing.md) | [История решений](../development/archive/README.md) |

ТЗ описывает ожидаемое поведение. Состояние реализации сверяйте по исходникам, тестам и результатам приёмки конкретной версии. Внешние исследования служат для сравнения и не определяют правила Ritmica.
