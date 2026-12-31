# Разработка Ritmica

[Правила проекта](../AGENTS.md) · [Маршрут агента](../.agents/00-index.md) · [Действующая документация](../docs/README.md) · [Передача работы](HANDOFF.md) · [Как вести материалы](../docs/contributing.md)

## Найти задачу

Для поручения с номером этапа выберите очередь по названию. Прочитайте её общие правила, карточку и связанное ТЗ. Если рядом есть отчёт, сверьте выполненные пункты и оставшиеся проверки с текущей веткой.

| Тема | Карточки и результаты | Основание |
| --- | --- | --- |
| Связи сущностей Ritmica | [13 этапов внедрения Relix](relations/README.md) · [Замеры до внедрения](reports/relations/README.md) | [ТЗ перехода на Relix](../docs/specs/relations-spec.md) |
| Визуальная доработка Ritmica | [8 этапов](ui-refinement/README.md) · [Аудит](reports/ui-refinement-audit.md) | [ТЗ по UI](../docs/specs/ui-refinement-spec.md) |
| Переиспользование компонентов | [Четыре этапа](ui-reuse/README.md) | [ТЗ](../docs/specs/ui-reuse-spec.md) |
| Обновление кабинета Ritmica | [12 этапов UX и UI](../docs/specs/cabinet-ux-spec.md#stages) · [Снимки и отчёт](reports/cabinet-ux/README.md) | [ТЗ](../docs/specs/cabinet-ux-spec.md) · [Сравнение с DIKIDI и VivaCRM](research-notes/cabinet-ux-dikidi-vivacrm.md) |
| Масштабирование Ritmica | [15 этапов и 42 задачи](schedule-reads/README.md) · [Аудит](reports/read-models/README.md) · [KYOP и Афина](research-notes/kyop-athena.md) | [Общее ТЗ на масштабирование и сопровождение](../docs/specs/schedule-reads-spec.md) |
| Архитектура и единый интерфейс | [9 этапов и 39 задач](architecture/README.md) | [ТЗ](../docs/specs/architecture-spec.md) |
| Модульность по Афине | [12 отчётов и вход в очередь](modularity/README.md) | [Карта модулей](../docs/modules/README.md) |
| Elixir и Ecto | [3 этапа и 17 задач](../docs/specs/elixir-ecto-spec.md#порядок-выполнения) | [Аудит и замеры](reports/elixir-ecto/README.md) |
| Бэкенд | [5 этапов](backend-stages/README.md) | [ТЗ](../docs/specs/backend-spec.md) |
| Фронтенд и админка | [Этапы](frontend-stages/README.md) · [Карта экранов](admin/README.md) | [Навигация](../docs/specs/workplace-navigation-spec.md) |
| Единый кабинет | [6 этапов](unified-workspace/README.md) | [ТЗ](../docs/specs/unified-workspace-spec.md) |
| Пространства локации | [3 этапа](branch-spaces/README.md) | [ТЗ](../docs/specs/branch-spaces-spec.md) |
| Онлайн-запись | [10 завершённых этапов первой поставки](booking-page/README.md) · [Прежний конструктор и 7 отчётов](booking-builder/README.md) | [Действующее ТЗ «Онлайн-запись по локациям»](../docs/specs/location-online-booking-spec.md) · [Сценарии приёмки](../docs/specs/location-online-booking-spec.md#acceptance) |
| Схемы компаний | [Хранилище, репетиция и переход](organization-schema-stages/README.md) | [Изоляция данных](../docs/engineering/organization-schemas.md) |
| Master и Pro | [Порядок поставки и приёмка](../docs/specs/master-pro-spec.md) | [Подключение бизнеса](../docs/product/client-onboarding.md) |

## Проверить качество и планы

- [Отчёты и приёмка](reports/README.md) — Master и Pro, журнал и результаты исправлений HarNexus.
- [Аудит интерфейсов](ui-audit/README.md) и [замечания](ui-audit/findings.md). Сначала проверьте, воспроизводится ли проблема в текущей версии.
- [Аудит HarNexus](harnexus-audit/README.md), [итоги](harnexus-audit/summary.md) и [очередь исправлений](harnexus-audit/backlog.md).
- [Планы продукта](planning/README.md) и [отложенные проверки первого запуска](archive/prebuild/technical-plan.md#очередь-отложенных-проверок-бэкенда).

## Найти материалы для сравнения

| Задача | Материалы |
| --- | --- |
| Оформление Ritmica | [Макет формы](design/README.md) · [Фирменные материалы](brand/ritmica/README.md) · [Структура лендинга](landing/README.md) |
| Сравнение форм и пути клиента | [Исследование клиентской записи](client-research/README.md) · [Рынок](market-research/README.md) · [Заметки](research-notes/README.md) |
| Меню и логика других сервисов | [YCLIENTS](yclients/README.md) · [vivaCRM](vivacrm/README.md) · [DIKIDI Business](research-notes/dikidi/README.md) |
| Технические варианты и ранние решения | [Исследования](technical-research/README.md) · [Архив](archive/README.md) |

Сравнения помогают понять сценарий. Для решения о поведении Ritmica используйте [ТЗ](../docs/specs/README.md) и действующие правила проекта.
