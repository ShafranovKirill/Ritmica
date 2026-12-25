# Этап 8 · Уведомления и каналы

25 декабря 2026 · [ТЗ](../../../../docs/specs/cabinet-ux-spec.md#s08) · [Реестр](../README.md) · [Макет Б](../../../design/cabinet-ux.pen)

Исходная сборка `7f0cc97f` на ветке `feat/cabinet-ux`. Перед правками у 852 файлов в `lib/` и `priv/static/` совпали контрольные суммы в рабочей папке и контейнере. Кадры Chrome сняты на 1440×900 и 390×844 в двух темах. Демо Pro открыто владельцем «Ритмика · Движение» в локации «Центр». Пути в демо указаны от `/panel/companies/1/`.

Ориентиры — [события](../stage-01/mockups/t68r3D.webp), [ошибка доставки](../stage-01/mockups/PTqfp.webp), [короткий редактор](../stage-01/mockups/tgAxd.webp), [VivaCRM V12–13 и V17–18](../../../design/vivacrm/vivacrm-map.pen) и [разделение уведомлений и оповещений в DIKIDI](../../../research-notes/dikidi/screens.md). В Ritmica сохраняется локальное меню этапа 2. У настроек область действия — компания, у истории — выбранная локация.

Для заполненной истории использована отдельная тестовая компания в `ritmica_test`. В тестовой транзакции созданы две записи о подтверждении по почте с исходами `failed` и `unknown`. Это имитация записей в журнале. Реальной отправки, запроса к провайдеру и подтверждения доставки не было.

## События

`settings/notifications?branch=1`. Раньше для проверки канала нужно было раскрыть каждое событие. Теперь видны получатель, момент, каналы, состояние и число событий, требующих внимания. Служебные сообщения клиентам отделены от оповещений сотрудникам.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/events-light-1440.jpg)](before/events-light-1440.jpg) | [![После](after/events-light-1440.jpg)](after/events-light-1440.jpg) |
| Светлая · 390 | [![До](before/events-light-390.jpg)](before/events-light-390.jpg) | [![После](after/events-light-390.jpg)](after/events-light-390.jpg) |
| Тёмная · 1440 | [![До](before/events-dark-1440.jpg)](before/events-dark-1440.jpg) | [![После](after/events-dark-1440.jpg)](after/events-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/events-dark-390.jpg)](before/events-dark-390.jpg) | [![После](after/events-dark-390.jpg)](after/events-dark-390.jpg) |

### Готовность каналов

Раньше готовность показывали короткими метками над событиями. Теперь у каждого канала есть ссылка на историю выбранной локации. Справа показана нижняя часть той же страницы.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/events-light-1440.jpg)](before/events-light-1440.jpg) | [![После](after/transports-light-1440.jpg)](after/transports-light-1440.jpg) |
| Светлая · 390 | [![До](before/events-light-390.jpg)](before/events-light-390.jpg) | [![После](after/transports-light-390.jpg)](after/transports-light-390.jpg) |
| Тёмная · 1440 | [![До](before/events-dark-1440.jpg)](before/events-dark-1440.jpg) | [![После](after/transports-dark-1440.jpg)](after/transports-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/events-dark-390.jpg)](before/events-dark-390.jpg) | [![После](after/transports-dark-390.jpg)](after/transports-dark-390.jpg) |

## Напоминание

В той же локации открыто правило напоминания. Раньше форма раскрывалась между соседними событиями. В боковом окне показаны условия визита, разрешённые каналы, их готовность и ссылки на историю. Для повторного визита указана необходимость согласия на маркетинг. Изменение правила не выдаёт согласие.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/reminder-light-1440.jpg)](before/reminder-light-1440.jpg) | [![После](after/reminder-light-1440.jpg)](after/reminder-light-1440.jpg) |
| Светлая · 390 | [![До](before/reminder-light-390.jpg)](before/reminder-light-390.jpg) | [![После](after/reminder-light-390.jpg)](after/reminder-light-390.jpg) |
| Тёмная · 1440 | [![До](before/reminder-dark-1440.jpg)](before/reminder-dark-1440.jpg) | [![После](after/reminder-dark-1440.jpg)](after/reminder-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/reminder-dark-390.jpg)](before/reminder-dark-390.jpg) | [![После](after/reminder-dark-390.jpg)](after/reminder-dark-390.jpg) |

## Маркетинговые рассылки

`settings/campaigns?branch=1`. Две кнопки разрешения SMS и Push не объясняли, доступна ли отправка. Разрешение и техническая готовность показаны раздельно. Третий блок показывает распределение статусов получателей последней созданной кампании по этому каналу. Отдельно обозначено отсутствие истории. Это сводка кампании, а не утверждение о доставке последнего сообщения.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/channels-light-1440.jpg)](before/channels-light-1440.jpg) | [![После](after/channels-light-1440.jpg)](after/channels-light-1440.jpg) |
| Светлая · 390 | [![До](before/channels-light-390.jpg)](before/channels-light-390.jpg) | [![После](after/channels-light-390.jpg)](after/channels-light-390.jpg) |
| Тёмная · 1440 | [![До](before/channels-dark-1440.jpg)](before/channels-dark-1440.jpg) | [![После](after/channels-dark-1440.jpg)](after/channels-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/channels-dark-390.jpg)](before/channels-dark-390.jpg) | [![После](after/channels-dark-390.jpg)](after/channels-dark-390.jpg) |

## История без сообщений

`operations/notifications?branch=1`. В демо нет доставок за выбранный период. Пустая история отделена от отсутствующего правила и отключённого канала.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/history-light-1440.jpg)](before/history-light-1440.jpg) | [![После](after/history-light-1440.jpg)](after/history-light-1440.jpg) |
| Светлая · 390 | [![До](before/history-light-390.jpg)](before/history-light-390.jpg) | [![После](after/history-light-390.jpg)](after/history-light-390.jpg) |
| Тёмная · 1440 | [![До](before/history-dark-1440.jpg)](before/history-dark-1440.jpg) | [![После](after/history-dark-1440.jpg)](after/history-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/history-dark-390.jpg)](before/history-dark-390.jpg) | [![После](after/history-dark-390.jpg)](after/history-dark-390.jpg) |

## История подтверждений

Тестовая локация, текущий день, событие «Подтверждение», канал «Почта». Две записи с разным исходом. Детали открываются поверх списка. В адресе сохраняются фильтры и идентификатор попытки.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/history-filtered-light-1440.jpg)](before/history-filtered-light-1440.jpg) | [![После](after/history-filtered-light-1440.jpg)](after/history-filtered-light-1440.jpg) |
| Светлая · 390 | [![До](before/history-filtered-light-390.jpg)](before/history-filtered-light-390.jpg) | [![После](after/history-filtered-light-390.jpg)](after/history-filtered-light-390.jpg) |
| Тёмная · 1440 | [![До](before/history-filtered-dark-1440.jpg)](before/history-filtered-dark-1440.jpg) | [![После](after/history-filtered-dark-1440.jpg)](after/history-filtered-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/history-filtered-dark-390.jpg)](before/history-filtered-dark-390.jpg) | [![После](after/history-filtered-dark-390.jpg)](after/history-filtered-dark-390.jpg) |

## Ошибка провайдера

Раньше под списком выводился технический код `provider_rejected`. В боковом окне доступны объяснение результата, переход к правилу и возврат в список.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/delivery-failed-light-1440.jpg)](before/delivery-failed-light-1440.jpg) | [![После](after/delivery-failed-light-1440.jpg)](after/delivery-failed-light-1440.jpg) |
| Светлая · 390 | [![До](before/delivery-failed-light-390.jpg)](before/delivery-failed-light-390.jpg) | [![После](after/delivery-failed-light-390.jpg)](after/delivery-failed-light-390.jpg) |
| Тёмная · 1440 | [![До](before/delivery-failed-dark-1440.jpg)](before/delivery-failed-dark-1440.jpg) | [![После](after/delivery-failed-dark-1440.jpg)](after/delivery-failed-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/delivery-failed-dark-390.jpg)](before/delivery-failed-dark-390.jpg) | [![После](after/delivery-failed-dark-390.jpg)](after/delivery-failed-dark-390.jpg) |

### Из ошибки к правилу

Слева прежняя точка входа. Справа открыто правило подтверждения с обратным переходом к конкретной попытке.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/delivery-failed-light-1440.jpg)](before/delivery-failed-light-1440.jpg) | [![После](after/source-rule-light-1440.jpg)](after/source-rule-light-1440.jpg) |
| Светлая · 390 | [![До](before/delivery-failed-light-390.jpg)](before/delivery-failed-light-390.jpg) | [![После](after/source-rule-light-390.jpg)](after/source-rule-light-390.jpg) |
| Тёмная · 1440 | [![До](before/delivery-failed-dark-1440.jpg)](before/delivery-failed-dark-1440.jpg) | [![После](after/source-rule-dark-1440.jpg)](after/source-rule-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/delivery-failed-dark-390.jpg)](before/delivery-failed-dark-390.jpg) | [![После](after/source-rule-dark-390.jpg)](after/source-rule-dark-390.jpg) |

## Связанный визит

Из деталей ошибки открыта та же синтетическая запись. Контроль защищённой формы визита.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/delivery-source-light-1440.jpg)](before/delivery-source-light-1440.jpg) | [![После](after/delivery-source-light-1440.jpg)](after/delivery-source-light-1440.jpg) |
| Светлая · 390 | [![До](before/delivery-source-light-390.jpg)](before/delivery-source-light-390.jpg) | [![После](after/delivery-source-light-390.jpg)](after/delivery-source-light-390.jpg) |
| Тёмная · 1440 | [![До](before/delivery-source-dark-1440.jpg)](before/delivery-source-dark-1440.jpg) | [![После](after/delivery-source-dark-1440.jpg)](after/delivery-source-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/delivery-source-dark-390.jpg)](before/delivery-source-dark-390.jpg) | [![После](after/delivery-source-dark-390.jpg)](after/delivery-source-dark-390.jpg) |

## Неизвестный исход

Тайм-аут не позволяет установить, получил ли клиент сообщение. Отдельная подсказка предлагает сверить статус у провайдера. Автоповтора нет.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/delivery-unknown-light-1440.jpg)](before/delivery-unknown-light-1440.jpg) | [![После](after/delivery-unknown-light-1440.jpg)](after/delivery-unknown-light-1440.jpg) |
| Светлая · 390 | [![До](before/delivery-unknown-light-390.jpg)](before/delivery-unknown-light-390.jpg) | [![После](after/delivery-unknown-light-390.jpg)](after/delivery-unknown-light-390.jpg) |
| Тёмная · 1440 | [![До](before/delivery-unknown-dark-1440.jpg)](before/delivery-unknown-dark-1440.jpg) | [![После](after/delivery-unknown-dark-1440.jpg)](after/delivery-unknown-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/delivery-unknown-dark-390.jpg)](before/delivery-unknown-dark-390.jpg) | [![После](after/delivery-unknown-dark-390.jpg)](after/delivery-unknown-dark-390.jpg) |

## Реализация и проверка

- [Реестр](../../../../lib/ritmica_web/live/operations/delivery_registry.ex), [история](../../../../lib/ritmica_web/live/operations/delivery_registry.html.heex) и [правила](../../../../lib/ritmica_web/live/operations/notification_rules.html.heex) используют существующее боковое окно и локальное меню. У истории своя проверка прав на приглашения из очереди.
- [Маркетинговые каналы](../../../../lib/ritmica_web/live/growth/growth_live.html.heex) читают [Campaigns.latest_by_channel/2](../../../../lib/ritmica/campaigns.ex) с правами CRM. Новая операция зарегистрирована в [реестре границ](../../../../scripts/boundaries/modules.txt).
- [Стили](../../../../priv/static/workplace/operations.css) ограничены новыми элементами уведомлений. Общие диалоги, формы визитов, журнал расписания, график, сайдбар и публичная запись не менялись.
- По итогам независимого ревью исправлены потеря подписанного курсора при переходе через настройки, сброс ссылки на исходное правило и отказ при просмотре истории без доступа к очереди. Повторное ревью подтвердило исправления.
- Chrome подтвердил работу меню при ширине контейнера 807 и 808 px (окна 1093 и 1094 px), возврат фокуса, Tab, Shift+Tab, Enter, стрелки, Escape, переходы назад и перезагрузку. При увеличении текста до 200% на 390 px не появилась горизонтальная прокрутка. После проверки расширена колонка статуса в напоминании, затем кадры сняты повторно.
- На обеих ширинах после перезагрузки правила фокус возвращается к ссылке «Настройка события» в деталях. В первом варианте временного сценария ожидался заголовок. Проверка фактического фокуса подтвердила возврат к инициатору. Из визита возвращались кнопкой браузера «Назад».
- На телефоне в обеих темах значение −1 отклонено с фокусом в поле часов. После «Продолжить редактирование» ввод сохранился. После выхода без сохранения при повторном открытии восстановилось исходное значение.
- 32 исходных и 40 итоговых JPEG. Для двух новых состояний показана прежняя точка входа. У тестовых компаний до и после различаются идентификаторы и время создания синтетических записей. Снимки и проверки не подтверждают работу внешних провайдеров.

### Команды

```sh
export MIX_ENV=test POSTGRES_PORT=32768 POSTGRES_DB=ritmica_test
mix test test/growth/{operations_workplace,growth_workplace,crm}_test.exs test/workplace/network_workspace_test.exs
mix test test/growth/operations_workplace_test.exs:973 test/workplace/visual_rules_test.exs
mix compile --warnings-as-errors
mix run --no-start --no-compile scripts/boundaries.exs
mix xref graph --format cycles --label compile-connected --fail-above 0
RITMICA_BROWSER=1 mix test --max-cases 1 test/browser/workplace_test.exs:226
node --check test/browser/workplace.mjs
git diff --check
```

Прошли 42 профильных теста и браузерный сценарий кабинета. Для снимков запущены временные сценарии Chrome через Playwright Core и отдельный ExUnit с изолированной тестовой компанией. В итоговом прогоне проверены обе темы и обе ширины. Перед браузерными тестами на порту 4000 останавливали только сервис `app`. База демо не сбрасывалась.

Финальный повтор после уточнения подсказки для 0 часов включал один профильный тест и три теста визуальных правил. Все четыре прошли. Проверки формата, компиляции и границ прошли, в реестре 852 модуля и 11 406 связей. Циклов компиляции нет. Дополнительная проверка `mix xref graph --format cycles --fail-above 0` завершилась с ошибкой из-за существующего цикла времени выполнения `Catalog ↔ Catalog.ServiceStaff`. Обе зависимости есть в исходной версии. Эти файлы на этапе 8 не менялись.
