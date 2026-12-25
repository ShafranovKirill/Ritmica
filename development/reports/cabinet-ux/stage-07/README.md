# Этап 7 · Клиенты, сегменты и воронка

25 декабря 2026 · [ТЗ](../../../../docs/specs/cabinet-ux-spec.md#s07) · [Реестр](../README.md) · [Образец Ritmica](../stage-01/README.md)

Исходная сборка от `a6967fefb` в ветке `feat/cabinet-ux`. Перед правками контрольные суммы всех 851 файлов `lib/` и `priv/static/` совпали с файлами контейнера демо. Исходные кадры сняты около 12:48 МСК. Chrome, 1440×900 и 390×844, обе темы, Pro, владелец «Ритмика · Движение», локация «Центр». Маршруты от `/panel/companies/1/`, данные синтетические.

Референсы для последовательности и компоновки взяты из [VivaCRM V28–32](../../../design/vivacrm/vivacrm-map.pen) и [DIKIDI, клиенты и возвращаемость](../../../research-notes/dikidi/README.md#navigation). В Ritmica примеры отделены от сохранённых сегментов. Воронка показывает расчётные этапы по записям и визитам. Для клиента используется [боковая карточка Ritmica](../before/service-drawer-light-1440.jpg).

Восемь сопоставимых состояний сняты до и после в обеих темах на ширинах 1440 и 390 px. В отчёте 32 кадра исходной сборки и 36 кадров обновлённой, включая четыре снимка разовой проверки.

<a id="segments"></a>

## Сегменты

`crm/segments?branch=1`. В исходной таблице примеры смешаны с сохранёнными сегментами. После обновления можно выбрать пример отдельно от списка сохранённых условий.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/segments-light-1440.jpg)](before/segments-light-1440.jpg) | [![После](after/segments-light-1440.jpg)](after/segments-light-1440.jpg) |
| Светлая · 390 | [![До](before/segments-light-390.jpg)](before/segments-light-390.jpg) | [![После](after/segments-light-390.jpg)](after/segments-light-390.jpg) |
| Тёмная · 1440 | [![До](before/segments-dark-1440.jpg)](before/segments-dark-1440.jpg) | [![После](after/segments-dark-1440.jpg)](after/segments-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/segments-dark-390.jpg)](before/segments-dark-390.jpg) | [![После](after/segments-dark-390.jpg)](after/segments-dark-390.jpg) |

<a id="segment-editor"></a>

## Редактор сегмента

`crm/segments?branch=1 → Создать сегмент`. В исходном редакторе поля были в общем блоке. После обновления условия разбиты на секции, сводка и проверка состава находятся в секции «Итог».

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/segments-new-light-1440.jpg)](before/segments-new-light-1440.jpg) | [![После](after/segments-new-light-1440.jpg)](after/segments-new-light-1440.jpg) |
| Светлая · 390 | [![До](before/segments-new-light-390.jpg)](before/segments-new-light-390.jpg) | [![После](after/segments-new-light-390.jpg)](after/segments-new-light-390.jpg) |
| Тёмная · 1440 | [![До](before/segments-new-dark-1440.jpg)](before/segments-new-dark-1440.jpg) | [![После](after/segments-new-dark-1440.jpg)](after/segments-new-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/segments-new-dark-390.jpg)](before/segments-new-dark-390.jpg) | [![После](after/segments-new-dark-390.jpg)](after/segments-new-dark-390.jpg) |

### Разовая проверка состава

До этапа предзаполненные условия открывались в редакторе без разовой проверки. Слева показана прежняя точка входа. Справа в секции «Итог» видны условия, время проверки и нулевой результат.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![Редактор](before/segments-new-light-1440.jpg)](before/segments-new-light-1440.jpg) | [![Результат](after/segment-preview-light-1440.jpg)](after/segment-preview-light-1440.jpg) |
| Светлая · 390 | [![Редактор](before/segments-new-light-390.jpg)](before/segments-new-light-390.jpg) | [![Результат](after/segment-preview-light-390.jpg)](after/segment-preview-light-390.jpg) |
| Тёмная · 1440 | [![Редактор](before/segments-new-dark-1440.jpg)](before/segments-new-dark-1440.jpg) | [![Результат](after/segment-preview-dark-1440.jpg)](after/segment-preview-dark-1440.jpg) |
| Тёмная · 390 | [![Редактор](before/segments-new-dark-390.jpg)](before/segments-new-dark-390.jpg) | [![Результат](after/segment-preview-dark-390.jpg)](after/segment-preview-dark-390.jpg) |

<a id="funnel"></a>

## Расчётная воронка

`crm/funnel?branch=1`. В карточках видны основание каждого этапа, период, число клиентов и сравнение с предыдущим этапом. Дополнительные выборки сохранены.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/funnel-light-1440.jpg)](before/funnel-light-1440.jpg) | [![После](after/funnel-light-1440.jpg)](after/funnel-light-1440.jpg) |
| Светлая · 390 | [![До](before/funnel-light-390.jpg)](before/funnel-light-390.jpg) | [![После](after/funnel-light-390.jpg)](after/funnel-light-390.jpg) |
| Тёмная · 1440 | [![До](before/funnel-dark-1440.jpg)](before/funnel-dark-1440.jpg) | [![После](after/funnel-dark-1440.jpg)](after/funnel-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/funnel-dark-390.jpg)](before/funnel-dark-390.jpg) | [![После](after/funnel-dark-390.jpg)](after/funnel-dark-390.jpg) |

## Клиентская база

`operations/clients?branch=1`. Список и фильтры сохранены. Разрешённые ссылки в сегменты и воронку дают вернуться к той же выборке.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/clients-light-1440.jpg)](before/clients-light-1440.jpg) | [![После](after/clients-light-1440.jpg)](after/clients-light-1440.jpg) |
| Светлая · 390 | [![До](before/clients-light-390.jpg)](before/clients-light-390.jpg) | [![После](after/clients-light-390.jpg)](after/clients-light-390.jpg) |
| Тёмная · 1440 | [![До](before/clients-dark-1440.jpg)](before/clients-dark-1440.jpg) | [![После](after/clients-dark-1440.jpg)](after/clients-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/clients-dark-390.jpg)](before/clients-dark-390.jpg) | [![После](after/clients-dark-390.jpg)](after/clients-dark-390.jpg) |

## Карточка клиента

`operations/clients?branch=1 → Клиент`. Карточка открывается поверх списка. В ней сохранены существующие вкладки и доступные действия.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/customer-light-1440.jpg)](before/customer-light-1440.jpg) | [![После](after/customer-light-1440.jpg)](after/customer-light-1440.jpg) |
| Светлая · 390 | [![До](before/customer-light-390.jpg)](before/customer-light-390.jpg) | [![После](after/customer-light-390.jpg)](after/customer-light-390.jpg) |
| Тёмная · 1440 | [![До](before/customer-dark-1440.jpg)](before/customer-dark-1440.jpg) | [![После](after/customer-dark-1440.jpg)](after/customer-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/customer-dark-390.jpg)](before/customer-dark-390.jpg) | [![После](after/customer-dark-390.jpg)](after/customer-dark-390.jpg) |

## Вкладка визитов

`Клиент → Визиты`. Ссылка «К записи» открывает существующий экран визита с контекстом возврата.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/customer-visits-light-1440.jpg)](before/customer-visits-light-1440.jpg) | [![После](after/customer-visits-light-1440.jpg)](after/customer-visits-light-1440.jpg) |
| Светлая · 390 | [![До](before/customer-visits-light-390.jpg)](before/customer-visits-light-390.jpg) | [![После](after/customer-visits-light-390.jpg)](after/customer-visits-light-390.jpg) |
| Тёмная · 1440 | [![До](before/customer-visits-dark-1440.jpg)](before/customer-visits-dark-1440.jpg) | [![После](after/customer-visits-dark-1440.jpg)](after/customer-visits-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/customer-visits-dark-390.jpg)](before/customer-visits-dark-390.jpg) | [![После](after/customer-visits-dark-390.jpg)](after/customer-visits-dark-390.jpg) |

## Экран визита

`visits/17` из вкладки визитов клиента. Контрольный кадр защищённой формы визита.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/visit-light-1440.jpg)](before/visit-light-1440.jpg) | [![После](after/visit-light-1440.jpg)](after/visit-light-1440.jpg) |
| Светлая · 390 | [![До](before/visit-light-390.jpg)](before/visit-light-390.jpg) | [![После](after/visit-light-390.jpg)](after/visit-light-390.jpg) |
| Тёмная · 1440 | [![До](before/visit-dark-1440.jpg)](before/visit-dark-1440.jpg) | [![После](after/visit-dark-1440.jpg)](after/visit-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/visit-dark-390.jpg)](before/visit-dark-390.jpg) | [![После](after/visit-dark-390.jpg)](after/visit-dark-390.jpg) |

## Возврат из визита

После выхода снова открыта вкладка визитов того же клиента. Снимки показывают начальную и обновлённую сборки после возврата по истории браузера.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![До](before/visit-return-light-1440.jpg)](before/visit-return-light-1440.jpg) | [![После](after/visit-return-light-1440.jpg)](after/visit-return-light-1440.jpg) |
| Светлая · 390 | [![До](before/visit-return-light-390.jpg)](before/visit-return-light-390.jpg) | [![После](after/visit-return-light-390.jpg)](after/visit-return-light-390.jpg) |
| Тёмная · 1440 | [![До](before/visit-return-dark-1440.jpg)](before/visit-return-dark-1440.jpg) | [![После](after/visit-return-dark-1440.jpg)](after/visit-return-dark-1440.jpg) |
| Тёмная · 390 | [![До](before/visit-return-dark-390.jpg)](before/visit-return-dark-390.jpg) | [![После](after/visit-return-dark-390.jpg)](after/visit-return-dark-390.jpg) |

## Что изменилось

- В списке сохранённых сегментов видны условия, последний расчёт, состояние регулярного пересчёта и разрешённые действия. В блоке примеров три общих варианта и два варианта для абонементов при доступном модуле и финансовых правах. Редактор открывает пример с заполненными условиями. [Экран](../../../../lib/ritmica_web/live/growth/growth_live.html.heex)
- Поля редактора собраны в последовательные секции с оглавлением и закреплённой кнопкой сохранения. Итог использует выбранные значения. Условие локации подписано по карточке клиента, а ручной этап карточки объяснён отдельно от расчётной воронки. [Редактор](../../../../lib/ritmica_web/live/growth/group_editor.html.heex)
- Разовая проверка показывает время расчёта, число совпадений и до пяти примеров. После изменения условий прежний результат помечается устаревшим. Проверка доступна для выключенного сегмента. Она оценивает текущие данные в области доступа роли и оставляет сохранённый состав, расписание пересчёта и отправку сообщений без изменений. Финансовые условия и сегменты с такими условиями скрыты от ролей без соответствующих прав. [CRM](../../../../lib/ritmica/crm.ex) · [Правила доступа и условия](../../../../lib/ritmica/crm/audience_filters.ex)
- Воронка объясняет, что число на каждой ступени относится ко всей истории выбранной локации. Процент рассчитывается от предыдущей ступени. При нулевом знаменателе выводится пояснение. Каждая ступень открывает соответствующую выборку. [Экран](../../../../lib/ritmica_web/live/growth/growth_live.html.heex) · [Расчёт CRM](../../../../lib/ritmica/crm/funnel.ex)
- Переходы между базой, воронкой, сегментом, клиентом и визитом сохраняют контекст источника. Возврат восстанавливает фильтр, сортировку, локацию и страницу. Боковое окно сегмента закрывается на время просмотра клиента и открывается снова при возврате. [Навигация](../../../../lib/ritmica_web/live/operations/operations_navigation.ex) · [Карточка](../../../../lib/ritmica_web/live/operations/customer_card.html.heex)

## Проверки и результат

- 36 профильных тестов прошли. Проверены сохранение из примера «Не были 30 дней и не записаны», разовая проверка до сохранения и после сохранения с выключенным пересчётом, пустая выборка, обе включительные границы дат, права на финансовые критерии, отказ по старой ссылке, переходы из клиента и визита.
- Два сценария Chrome прошли. Проверены оглавление и фокус, предпросмотр исходных и изменённых условий, выход из редактора с пустым названием и серверной ошибкой, закрытие по Escape, одно модальное окно в переходе к клиенту и возврат. Сценарий с журналом и визитом служит контрольной проверкой защищённого интерфейса.
- На демо проверены обе темы при 1440×900 и 390×844, дополнительно ширины 320, 600, 768 и 1024 px. Горизонтального переполнения не обнаружено. Проверены длинные значения, Tab, Shift+Tab, Enter, стрелка и Escape, возврат через визит, восстановление фильтров и фокуса.
- Форматирование изменённых файлов Elixir, компиляция со строгими предупреждениями, матрица групп и `git diff --check` прошли. Границы охватили 852 модуля и 11 392 связи, исключений нет. Xref не обнаружил циклов compile-connected.
- При ревью исправлены обработка сохранённых числовых условий, освобождение подтверждения выхода при ошибках формы и регистрация двух чтений CRM. Повторное ревью пройдено. Демо пересобрано на порту 4000, `/health/ready` вернул HTTP 200.

### Команды

```bash
export MIX_ENV=test POSTGRES_PORT=32768 POSTGRES_DB=ritmica_test
git diff --name-only -z a6967fefb -- '*.ex' '*.exs' | xargs -0 mix format --check-formatted
mix compile --warnings-as-errors
elixir scripts/test_groups.exs matrix
mix run --no-start --no-compile scripts/boundaries.exs
mix xref graph --format cycles --label compile-connected
mix test --max-cases 1 test/growth/{crm,growth_workplace,operations_workplace}_test.exs test/workplace/{entity_navigation,visual_rules}_test.exs
docker compose stop app
RITMICA_BROWSER=1 mix test --max-cases 1 test/browser/workplace_test.exs:226 test/browser/workplace_test.exs:98
git diff --check
unset MIX_ENV POSTGRES_PORT POSTGRES_DB
./scripts/demo.sh
```
