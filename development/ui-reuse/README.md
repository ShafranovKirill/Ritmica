# Компоненты Ritmica

[Разработка](../README.md) · [ТЗ и критерии приёмки](../../docs/specs/ui-reuse-spec.md) · [Передача работы](../HANDOFF.md)

Одна сессия на этап в основной рабочей папке, ветка `codex/ui-reuse`. Прочитать общие условия ТЗ и свою карточку по ссылке. Выполнять только её. После успешной приёмки записать результат ниже и передать ровно один следующий этап отдельной сессии по AGENTS.md. После четвёртого дать общий итог. При неопределённом результате запуска сверить список сессий до повтора.

| Этап | Карточка | Состояние |
| --- | --- | --- |
| 1 | [Навигация внутри формы и страницы](../../docs/specs/ui-reuse-spec.md#stage-1) | Выполнен |
| 2 | [Кнопки, поля и действия форм](../../docs/specs/ui-reuse-spec.md#stage-2) | Выполнен |
| 3 | [Диалоги, сообщения и состояния](../../docs/specs/ui-reuse-spec.md#stage-3) | Выполнен |
| 4 | [Таблицы, каркас кабинета и завершение](../../docs/specs/ui-reuse-spec.md#stage-4) | К запуску |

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

### 2. Кнопки, поля и действия форм · 29.12.2026

Ветка `codex/ui-reuse`, вход b0f8debb. У [WorkplaceControls](../../lib/ritmica_web/components/workplace_controls.ex) одна карта вариантов для кнопки и ссылки. В lib/ritmica_web теперь 363 вызова button, 150 action_link с учётом [пагинации](../../lib/ritmica_web/components/pagination.ex), 21 save_button и три copy_field с полным именем модуля. При сравнении по файлам сохранились количества phx-target, phx-click, phx-submit, phx-change, patch, navigate, href и data-confirm. Для скачивания [картинки свободных окон](../../lib/ritmica_web/live/operations/availability.html.heex) схема data передана Phoenix явно.

В live/ на 538505da из 349 открывающих тегов SaladUI.Button.button простой поиск до первого `>` с точным классом `work-button work-outline` давал 71 без variant. Разбор полных тегов с выражениями HEEx добавил три, ещё два имели дополнительные классы appointment-remove-trigger и publication-mobile-switch. Перенесены все 76. В live/ осталось 26 прямых вызовов, среди них нет work-outline без варианта. Алиасов Button не обнаружено.

| Группа | Решение |
| --- | --- |
| [Вход](../../lib/ritmica_web/components/workplace_layout.ex), [журнал](../../lib/ritmica_web/live/journal/journal_editor.html.heex), [публикация](../../lib/ritmica_web/live/publication/publication_live.html.heex) | AdminFields.field хранит подпись, единицы и связи с подсказкой и ошибкой. Поля просмотра с id без name исключены из отправки. Отдельные кнопки копирования с редактором кода, собственной раскладкой или общей областью обратной связи сохраняют data-copy-field |
| [Смены](../../lib/ritmica_web/components/staff_schedule_dialog.ex), [сотрудник](../../lib/ritmica_web/live/studio/staff_editor.ex), [настройки](../../lib/ritmica_web/components/settings.ex) | interval сохраняет необязательное время и конфликт конца смены. radio объединяет варианты с подписью до или после поля. save_bar учитывает загрузку. Автосохранение, подтверждения и проверка прав прежние |
| [Журнал](../../lib/ritmica_web/live/journal/new_journal_entry.ex), [занятие](../../lib/ritmica_web/live/groups/session_body.html.heex), [график](../../lib/ritmica_web/live/studio/work_schedule_live.ex) | Сохранены закрепление, строки меню, ячейки времени, триггеры фильтров и сегментированные ссылки с is-current. У [оплаты](../../lib/ritmica_web/live/journal/visit_finance.ex) четыре триггера принадлежат Accordion |
| [Боковая панель](../../lib/ritmica_web/components/branch_panel_ui.ex), [календарь](../../lib/ritmica_web/components/month_calendar.ex), [фото](../../lib/ritmica_web/components/photo_gallery.ex) | Звезда, меню, календарная сетка, ручки, закрытие и три подписи live_file_input сохраняют собственную семантику и фокус. Аналогично оставлены выбор периода, OTP, кадрирование и редакторы текста |

Обновлены [кнопки](../../docs/rules/visual/buttons.md) и [формы](../../docs/rules/visual/forms.md). [Проверка разметки](../../test/workplace/visual_rules_test.exs) охватывает переходы, скачивание, обязательное имя иконки и блокировку. [Chrome](../../test/browser/ui_integrity.mjs) проверяет FormData, required, readonly, label, hint, error, клавиатуру, видимый фокус, отмену и отправку в обеих темах на 390 и 1440 px.

На отдельных экземплярах PostgreSQL 17 с ritmica_test проверены кабинет, вход, публичная запись, каталог, смены, финансы и журнал. В промежуточном прогоне на 55439 пересеклись тестовые транзакции, оставался занятый slug, а часть модулей загрузилась до перекомпиляции. Все затронутые наборы перепроверены изолированно. В профильном прогоне из 191 теста один выявил потерю aria-describedby при конфликте смен. Исправлено через external_error_id, [тест](../../test/catalog/studio_workplace_test.exs) дополнительно проверяет aria-invalid. Прошли прогоны на 68 и 76 тестов. Все 13 сценариев Chrome прошли с учётом повторного запуска четырёх тестов после тайм-аута фокуса услуги. Демо восстановлено.

Полный прогон во время разработки дал 821 тест, 5 сбоев, отдельно исключены 13 браузерных. Все четыре сбоя интерфейса прошли вместе на итоговом коде. Вне этапа воспроизводится [проверка аудита](../../test/foundation/business_audit_test.exs#L5) для branch_map_previews. Тест и [миграция](../../priv/repo/migrations/20261224000300_booking_map_previews.exs) не менялись с 538505da. Полный набор после исправлений не повторялся. Формат, компиляция с warnings-as-errors, ссылки и git diff --check прошли. check_ui даёт 304 замечания в 65 файлах, новых 0. Далее этап 3.

### 3. Диалоги, сообщения и состояния · 29.12.2026

Ветка `codex/ui-reuse`, вход 6a89def9. [WorkplaceControls](../../lib/ritmica_web/components/workplace_controls.ex) и [правила применения](../../docs/rules/visual/forms.md) объединяют три повторяющихся фрагмента. Запросы журнала, доступ, маршруты и события сохранения не менялись.

- `leave_dialog` обслуживает [правила уведомлений](../../lib/ritmica_web/live/operations/notification_rules.html.heex), [сегменты](../../lib/ritmica_web/live/growth/growth_live.html.heex) и [онлайн-запись](../../lib/ritmica_web/live/publication/location_booking_live.ex). Последняя задаёт общие для редакторов локации подписи и ID. Сохранены [обработчики](../../priv/static/workplace/editors.js). У [занятия](../../lib/ritmica_web/live/groups/session_card.html.heex) собственный расчёт последствий, у [интеграции](../../lib/ritmica_web/live/operator/operator_integration_fields.ex) два намерения отправки, у [модулей компании](../../lib/ritmica_web/live/operator/operator_live.html.heex) подтверждение отключения через событие.
- `empty_state` заменил 41 литерал с work-empty в начале класса и 9 с work-card перед ним. В live/ осталось 0. [FilterBar.empty](../../lib/ritmica_web/components/filter_bar.ex) объявляет результат отдельно от ссылки сброса. [Журнал](../../lib/ritmica_web/live/journal/workplace_live.html.heex) сохраняет действие владельца и подсказку администратора. У [обзора дня](../../lib/ritmica_web/live/workplace/branch_day_cards.ex) остались компактные строки, у [доставок](../../lib/ritmica_web/live/operations/delivery_registry.html.heex) отдельная рамка с пояснением, у [смен](../../lib/ritmica_web/live/studio/work_schedule_live.ex) подписи ячеек.
- `alert` объединяет предупреждения, статусы и ошибки. В финансах, маркетинге и редакторе уведомлений исключено повторное объявление ошибки на фоне формы. У [студии](../../lib/ritmica_web/live/studio/studio_live.html.heex) и интеграций оставлен toast со своими событиями отмены. [SharedItem](../../lib/ritmica_web/components/shared_item.ex) сохраняет состояния общих услуг, акций и видов, [Loading](../../lib/ritmica_web/components/loading.ex) отвечает за ожидание. Составные отказы с повтором, конфликты и ошибки конкретных полей остаются у экранов.

Первый прогон 109 тестов выявил потерю p[role=status] при поиске контрагента и лишнее объявление в пустом листе ожидания. После исправления на ritmica_test (55439) прошли 229 тестов с --max-cases 1. В Chrome с RITMICA_BROWSER=1 прошли 4 сценария, включая [обе темы и ширины 390/1440](../../test/browser/ui_integrity.mjs), [правило и сегмент](../../test/browser/workplace.mjs), [онлайн-запись](../../test/browser/location_booking.mjs) и [форму локации](../../test/browser/studio_location_forms.mjs). Проверены ошибки, сохранение, отказ, Escape, возврат фокуса, повторное открытие и отмена. Демо восстановлено. Формат, компиляция с warnings-as-errors, ссылки и git diff --check прошли. check_ui даёт 304 замечания в 65 файлах, новых 0. Далее этап 4.
