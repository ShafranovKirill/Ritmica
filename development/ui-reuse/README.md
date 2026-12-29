# Компоненты Ritmica

[Разработка](../README.md) · [ТЗ и критерии приёмки](../../docs/specs/ui-reuse-spec.md) · [Передача работы](../HANDOFF.md)

Одна сессия на этап в основной рабочей папке, ветка `codex/ui-reuse`. Прочитать общие условия ТЗ и свою карточку по ссылке. Выполнять только её. После успешной приёмки записать результат ниже и передать ровно один следующий этап отдельной сессии по AGENTS.md. После четвёртого дать общий итог. При неопределённом результате запуска сверить список сессий до повтора.

| Этап | Карточка | Состояние |
| --- | --- | --- |
| 1 | [Навигация внутри формы и страницы](../../docs/specs/ui-reuse-spec.md#stage-1) | Выполнен |
| 2 | [Кнопки, поля и действия форм](../../docs/specs/ui-reuse-spec.md#stage-2) | К запуску |
| 3 | [Диалоги, сообщения и состояния](../../docs/specs/ui-reuse-spec.md#stage-3) | Ожидает 2 |
| 4 | [Таблицы, каркас кабинета и завершение](../../docs/specs/ui-reuse-spec.md#stage-4) | Ожидает 3 |

## Результаты

Исходный срез 538505da. До реализации проверка node scripts/check_ui.mjs показала 305 замечаний в 66 файлах, новых 0. Исходные числа и границы миграции приведены в ТЗ.

### 1. Навигация · 29.12.2026

Ветка `codex/ui-reuse`, вход 2095a61c. Карта по [маршрутам](../../lib/ritmica_web/router.ex), шаблонам и обработчикам. Права и состав разделов остаются у экранов.

| Экран | URL и состояние | Решение |
| --- | --- | --- |
| [Локация](../../lib/ritmica_web/live/studio/branch_fields.html.heex) в /panel и создание в /admin | Внутри формы URL прежний, поля остаются в DOM, Editor хранит черновик | SectionTabs для настроек, stacked при создании с отдельной целью для пространств. У Master сохранён вход через настройки мастера |
| [Услуга](../../lib/ritmica_web/live/studio/service_fields.html.heex) в /panel | add_service, service и copy_service открывают форму. Выбор подраздела локальный, изменения полей обрабатывает LiveView | Перенесены все три панели Master и Pro в SectionTabs. При managed_schedule используется stacked. Сохранены ID, ограничения по локациям и исполнителям. [ServiceEditor](../../priv/static/workplace/service-editor.js) отвечает за снятие назначения и возврат фокуса. Удалены локальные вкладки, клавиши и CSS |
| [Сотрудник](../../lib/ritmica_web/live/studio/staff_editor.ex) и [сегмент маркетинга](../../lib/ritmica_web/live/growth/group_editor.html.heex) | URL внутри формы прежний, доступные блоки видны вместе, черновик у редактора | Оставлен section_nav с переводом фокуса. Профиль сотрудника переключает URL через header_tabs |
| [Компания и контрагенты /admin](../../lib/ritmica_web/live/operator/operator_live.html.heex), [настройки /panel](../../lib/ritmica_web/components/branch_settings_navigation.ex), услуги, финансы, уведомления, [публикация](../../lib/ritmica_web/live/publication/publication_live.html.heex) | Маршрут или параметры URL определяют данные и доступ, переходы контролирует LiveView | Сохранены WorkplaceSidebar и навигация шапки, включая фильтрацию по правам и режиму. В редакторах остаётся проверка несохранённых изменений |
| [Занятие](../../lib/ritmica_web/live/groups/session_card.html.heex), визит, клиент, карточки каталога | tab или record_tab, patch с возвратом и проверкой доступа к истории и заметкам | Сохранён DetailPanel и его ссылки |
| [Редактор записи](../../lib/ritmica_web/live/journal/new_journal_entry.ex) | Без смены URL, сервер хранит panel, пагинация истории зависит от панели | Оставлены событие panel и [appointment:panel](../../priv/static/workplace/booking-editor.js). Фильтры, периоды отчётов, шаги настройки и подтверждения сохраняют свои действия |

[Общие правила](../../docs/rules/visual/README.md) уточнены. [Обработчик ошибок](../../priv/static/workplace/editors.js) раскрывает секцию до фокуса. Проверены [создание, изменение и копирование услуги](../../test/browser/service_sections.mjs), [локация](../../test/browser/studio_location_forms.mjs), [независимость экземпляров](../../test/browser/ui_integrity.mjs), обновление LiveView, черновик, ошибка скрытого поля, клавиатура и фокус, обе темы, 390/1440 px.

На ritmica_test (55439) прошли 50 тестов studio_workplace, service_spaces, editor_fields и 8 тестов operator_business_profile, ui_integrity и двух сценариев workplace с RITMICA_BROWSER=1. Фоновые соединения с 127.0.0.1 отклонялись проверкой origin, сценарии работали на localhost. Формат, компиляция с warnings-as-errors, git diff --check прошли, check_ui 305 замечаний в 66 файлах, новых 0. Далее этап 2.
