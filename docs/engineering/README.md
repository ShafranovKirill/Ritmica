# Архитектура данных и проверки

[Все документы](../README.md) · [Запуск и релиз](../operations/runbook.md)

- [Модули и владельцы данных](../modules/README.md) — публичные операции, зависимости и границы ответственности.
- [Общее ТЗ масштабирования](../specs/schedule-reads-spec.md#stages) — порядок внедрения, [контракты](../specs/schedule-reads-spec.md#maintenance), [диагностика](../specs/schedule-reads-spec.md#coverage) и [ночные отчёты](../specs/schedule-reads-spec.md#nightly).
- [Общая дневная проекция](schedule-projections.md) — контракт хранения и фонового пересчёта Master и Pro. [Проверки](schedule-checks.md) — выбор сценариев для новых функций и измерение нагрузки.
- [Снимок схемы PostgreSQL](database/README.md) — проверка таблиц, внешних ключей и индексов после миграций с помощью tbls.
- [Схемы компаний](organization-schemas.md) — выбор хранилища и изоляция. [Этапы внедрения](../../development/organization-schema-stages/README.md) содержат порядок репетиции.
- [CI и тестирование](ci.md) — выбор группы, контейнерный образ, готовность и репетиция возврата.
- [Приёмка модульности](../../development/modularity/README.md) — отчёты и проверяемые артефакты. Сопоставляйте старые измерения с текущей версией.
