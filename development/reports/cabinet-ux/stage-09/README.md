# Этап 9 · Кампании от первого входа до результата

25 декабря 2026 · ветка `feat/cabinet-ux` · `0d3a0da7` → `527a95e2` · [ТЗ](../../../../docs/specs/cabinet-ux-spec.md#s09) · [Реестр](../README.md)

Принято на тестовом транспорте. В Chrome владелец Pro открывал `/panel/companies/{org}/crm/campaigns?branch={branch}` в Main. В каждой транзакции собственная синтетическая компания. Старые кадры демо заменены в сравнении свежим исходным прогоном. Для новых состояний слева показана прежняя точка входа. Условия тестовой отправки добавлены после исходной съёмки.

В [Pen](../../../design/cabinet-ux.pen) повторены [кампания без аудитории](../stage-01/mockups/kmH9i.webp) и [короткий редактор](../stage-01/mockups/tgAxd.webp). Ориентиры R, [V12–13 и V28–30](../../../design/vivacrm/vivacrm-map.pen), [DIKIDI](../../../research-notes/dikidi/README.md#navigation). В Ritmica редактор открывается справа, условия берутся из CRM, разрешение канала и согласие клиента проверяются отдельно.

## Пустой список

Основное действие осталось в шапке. Настройки открывают локальное меню уведомлений.

| Размер и тема | До | После |
| --- | --- | --- |
| 1440×900, светлая | [![Пустой список, светлая, 1440](before/campaigns-light-1440.jpg)](before/campaigns-light-1440.jpg) | [![Пустой список, светлая, 1440](after/campaigns-light-1440.jpg)](after/campaigns-light-1440.jpg) |
| 1440×900, тёмная | [![Пустой список, тёмная, 1440](before/campaigns-1440.jpg)](before/campaigns-1440.jpg) | [![Пустой список, тёмная, 1440](after/campaigns-1440.jpg)](after/campaigns-1440.jpg) |
| 390×844, светлая | [![Пустой список, светлая, 390](before/campaigns-light-390.jpg)](before/campaigns-light-390.jpg) | [![Пустой список, светлая, 390](after/campaigns-light-390.jpg)](after/campaigns-light-390.jpg) |
| 390×844, тёмная | [![Пустой список, тёмная, 390](before/campaigns-390.jpg)](before/campaigns-390.jpg) | [![Пустой список, тёмная, 390](after/campaigns-390.jpg)](after/campaigns-390.jpg) |

## Первая аудитория

Вместо тупика доступны шаблон и создание сегмента. После сохранения условия видны в той же кампании.

| Размер и тема | До | После |
| --- | --- | --- |
| 1440×900, светлая | [![Первая аудитория, светлая, 1440](before/campaigns-new-light-1440.jpg)](before/campaigns-new-light-1440.jpg) | [![Первая аудитория, светлая, 1440](after/campaigns-new-light-1440.jpg)](after/campaigns-new-light-1440.jpg) |
| 1440×900, тёмная | [![Первая аудитория, тёмная, 1440](before/campaigns-new-1440.jpg)](before/campaigns-new-1440.jpg) | [![Первая аудитория, тёмная, 1440](after/campaigns-new-1440.jpg)](after/campaigns-new-1440.jpg) |
| 390×844, светлая | [![Первая аудитория, светлая, 390](before/campaigns-new-light-390.jpg)](before/campaigns-new-light-390.jpg) | [![Первая аудитория, светлая, 390](after/campaigns-new-light-390.jpg)](after/campaigns-new-light-390.jpg) |
| 390×844, тёмная | [![Первая аудитория, тёмная, 390](before/campaigns-new-390.jpg)](before/campaigns-new-390.jpg) | [![Первая аудитория, тёмная, 390](after/campaigns-new-390.jpg)](after/campaigns-new-390.jpg) |

## Проверка

Сегмент «Первый визит», SMS. Из 31 клиента у 30 нет согласия. К отправке один. Возврат из настройки требует новой проверки.

| Размер и тема | До | После |
| --- | --- | --- |
| 1440×900, светлая | [![Проверка, светлая, 1440](before/campaigns-new-light-1440.jpg)](before/campaigns-new-light-1440.jpg) | [![Проверка, светлая, 1440](after/preview-light-1440.jpg)](after/preview-light-1440.jpg) |
| 1440×900, тёмная | [![Проверка, тёмная, 1440](before/campaigns-new-1440.jpg)](before/campaigns-new-1440.jpg) | [![Проверка, тёмная, 1440](after/preview-1440.jpg)](after/preview-1440.jpg) |
| 390×844, светлая | [![Проверка, светлая, 390](before/campaigns-new-light-390.jpg)](before/campaigns-new-light-390.jpg) | [![Проверка, светлая, 390](after/preview-light-390.jpg)](after/preview-light-390.jpg) |
| 390×844, тёмная | [![Проверка, тёмная, 390](before/campaigns-new-390.jpg)](before/campaigns-new-390.jpg) | [![Проверка, тёмная, 390](after/preview-390.jpg)](after/preview-390.jpg) |

## Карточка результата

После подтверждения один получатель ожидает обработки, 30 пропущены. Фильтр причины применяется до курсора. Просмотр не отправляет сообщения.

| Размер и тема | До | После |
| --- | --- | --- |
| 1440×900, светлая | [![Карточка результата, светлая, 1440](before/campaigns-new-light-1440.jpg)](before/campaigns-new-light-1440.jpg) | [![Карточка результата, светлая, 1440](after/results-light-1440.jpg)](after/results-light-1440.jpg) |
| 1440×900, тёмная | [![Карточка результата, тёмная, 1440](before/campaigns-new-1440.jpg)](before/campaigns-new-1440.jpg) | [![Карточка результата, тёмная, 1440](after/results-1440.jpg)](after/results-1440.jpg) |
| 390×844, светлая | [![Карточка результата, светлая, 390](before/campaigns-new-light-390.jpg)](before/campaigns-new-light-390.jpg) | [![Карточка результата, светлая, 390](after/results-light-390.jpg)](after/results-light-390.jpg) |
| 390×844, тёмная | [![Карточка результата, тёмная, 390](before/campaigns-new-390.jpg)](before/campaigns-new-390.jpg) | [![Карточка результата, тёмная, 390](after/results-390.jpg)](after/results-390.jpg) |

## Заполненный реестр

Сегмент, канал, местное время и фактические счётчики видны в строке. Номер вторичен.

| Размер и тема | До | После |
| --- | --- | --- |
| 1440×900, светлая | [![Заполненный реестр, светлая, 1440](before/campaigns-light-1440.jpg)](before/campaigns-light-1440.jpg) | [![Заполненный реестр, светлая, 1440](after/registry-light-1440.jpg)](after/registry-light-1440.jpg) |
| 1440×900, тёмная | [![Заполненный реестр, тёмная, 1440](before/campaigns-1440.jpg)](before/campaigns-1440.jpg) | [![Заполненный реестр, тёмная, 1440](after/registry-1440.jpg)](after/registry-1440.jpg) |
| 390×844, светлая | [![Заполненный реестр, светлая, 390](before/campaigns-light-390.jpg)](before/campaigns-light-390.jpg) | [![Заполненный реестр, светлая, 390](after/registry-light-390.jpg)](after/registry-light-390.jpg) |
| 390×844, тёмная | [![Заполненный реестр, тёмная, 390](before/campaigns-390.jpg)](before/campaigns-390.jpg) | [![Заполненный реестр, тёмная, 390](after/registry-390.jpg)](after/registry-390.jpg) |

## Реализация и проверки

[GrowthLive](../../../../lib/ritmica_web/live/growth/growth_live.ex) связывает переход с компанией, локацией и ключом операции. [Окно](../../../../lib/ritmica_web/live/growth/growth_live.html.heex) использует WorkplaceControls.editor_dialog, GroupSheet и прежнюю компоновку уведомлений. [CampaignComposer](../../../../lib/ritmica_web/live/growth/campaign_composer.ex) хранит текст только в текущем LiveView. Полная перезагрузка сбрасывает ввод. При выходе с изменениями доступны продолжение и отказ. [CampaignRegistry](../../../../lib/ritmica_web/live/growth/campaign_registry.ex) и [Campaigns](../../../../lib/ritmica/campaigns.ex) получают статусы одним групповым запросом для страницы. Создание пустой кампании ограничено в интерфейсе. Доменный контракт запуска сохранён.

- 47 тестов без ошибок, включая ввод 500 символов, пустой сегмент, полное исключение, 1 000 и 1 001 строку, повтор ключа, изменение состава и отзыв согласия, фильтр, смену локации и отказ администратору. Проверена обработка тестовым адаптером. Внешних отправок нет.
- Два успешных прогона Chrome. При съёмке пройдены шаблон → сегмент → настройка → повторная проверка → продолжение → результат → список. Исправлено чтение даты из inserted_at. В постоянном сценарии проверены сохранённый сегмент, Tab, Shift+Tab, Enter, стрелка, Escape в меню и окне, отказ и возврат фокуса. Также пройдены соседние настройки и карточка клиента.
- Форматирование, компиляция, синтаксис JS, границы, циклы компиляции и diff прошли. Полный CI не запускался. На 32768 исходная фикстура упала из-за отсутствия branch_spaces. На 55439 применена миграция тестовой базы и выполнены проверки. Восстановлен прежний контейнер демо без пересборки.

```sh
export MIX_ENV=test POSTGRES_PORT=55439 POSTGRES_DB=ritmica_test
mix format --check-formatted
mix compile --warnings-as-errors
mix test test/growth/{crm,growth_workplace,operations_workplace}_test.exs test/workplace/{network_workspace,visual_rules}_test.exs
RITMICA_BROWSER=1 mix test --max-cases 1 test/browser/workplace_test.exs:226
node --check test/browser/workplace.mjs
mix run --no-start --no-compile scripts/boundaries.exs
mix xref graph --format cycles --label compile-connected --fail-above 0
git diff --check
```
