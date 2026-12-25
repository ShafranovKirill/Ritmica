# Этап 5 · Сотрудники и каталог

25 декабря 2026 · [ТЗ](../../../../docs/specs/cabinet-ux-spec.md#s05) · [Реестр](../README.md) · [Образец Ritmica](../../../design/cabinet-ux.pen)

До изменений использован `b6bbcd96` на `feat/cabinet-ux`. Обе серии сняты в Chrome на локальном демо, Pro, владелец «Ритмика · Движение», локация «Центр». Размеры 1440×900 и 390×844, светлая и тёмная темы. Пути указаны относительно `/panel/companies/1/`. В двух формах открыт пустой черновик. Карточка открыта по имени услуги из списка. Все данные синтетические.

## Образцы и реализация

- Из [VT03](../../../vivacrm/Экраны/03-создание-сотрудника/README.md) и [V44–48](../../../design/vivacrm/vivacrm-map.pen) взяли разделение профиля, работы и доступа. В [форме сотрудника](../../../../lib/ritmica_web/live/studio/staff_editor.ex) можно работать без учётной записи или выбрать для входа другие локации. Разделы используют AdminFields.section_nav и SaladUI.Card. Сохранение блокируется на время загрузки фотографии.
- В [VT04](../../../vivacrm/Экраны/04-услуги/README.md), V37, [D09–12](../../../design/dikidi/live.pen) и [DS03–05](../../../design/dikidi-map.pen) сверили последовательность выбора категории, формата и назначений. В [форме услуги](../../../../lib/ritmica_web/live/studio/service_fields.html.heex) сохранены варианты Master и Pro и прежние правила расчёта. [Стили](../../../../priv/static/workplace/service-attachment.css) ограничены редакторами и новыми группами.
- [Карточка](../../../../lib/ritmica_web/live/studio/catalog_section.html.heex) сохранила [стандартную панель](../before/service-drawer-light-1440.jpg). [Загрузка карточки](../../../../lib/ritmica_web/live/studio/catalog_read.ex) отделена от данных редактора. [Запрос назначений](../../../../lib/ritmica/catalog/service_staff.ex) проверяет права на сотрудников и локации. Скрытие категории не отменяет назначения. Данные расписания и публичные правила не менялись.

## Добавление сотрудника

`network/team?add_performer=1&branch=1`

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая, 1440 | [![Добавление сотрудника, до, светлая, 1440](before/staff-light-1440.jpg)](before/staff-light-1440.jpg) | [![Добавление сотрудника, после, светлая, 1440](after/staff-light-1440.jpg)](after/staff-light-1440.jpg) |
| Светлая, 390 | [![Добавление сотрудника, до, светлая, 390](before/staff-light-390.jpg)](before/staff-light-390.jpg) | [![Добавление сотрудника, после, светлая, 390](after/staff-light-390.jpg)](after/staff-light-390.jpg) |
| Тёмная, 1440 | [![Добавление сотрудника, до, тёмная, 1440](before/staff-dark-1440.jpg)](before/staff-dark-1440.jpg) | [![Добавление сотрудника, после, тёмная, 1440](after/staff-dark-1440.jpg)](after/staff-dark-1440.jpg) |
| Тёмная, 390 | [![Добавление сотрудника, до, тёмная, 390](before/staff-dark-390.jpg)](before/staff-dark-390.jpg) | [![Добавление сотрудника, после, тёмная, 390](after/staff-dark-390.jpg)](after/staff-dark-390.jpg) |

Раньше публичное описание приходилось проходить до выбора локаций. Теперь после имени и специализации идут места работы и образец цвета, затем роль и вход. Фото и описание собраны в разделе для клиентов. Оглавление позволяет сразу перейти к нужному разделу.

## Добавление услуги

`settings/services?add_service=1&branch=1`

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая, 1440 | [![Добавление услуги, до, светлая, 1440](before/service-new-light-1440.jpg)](before/service-new-light-1440.jpg) | [![Добавление услуги, после, светлая, 1440](after/service-new-light-1440.jpg)](after/service-new-light-1440.jpg) |
| Светлая, 390 | [![Добавление услуги, до, светлая, 390](before/service-new-light-390.jpg)](before/service-new-light-390.jpg) | [![Добавление услуги, после, светлая, 390](after/service-new-light-390.jpg)](after/service-new-light-390.jpg) |
| Тёмная, 1440 | [![Добавление услуги, до, тёмная, 1440](before/service-new-dark-1440.jpg)](before/service-new-dark-1440.jpg) | [![Добавление услуги, после, тёмная, 1440](after/service-new-dark-1440.jpg)](after/service-new-dark-1440.jpg) |
| Тёмная, 390 | [![Добавление услуги, до, тёмная, 390](before/service-new-dark-390.jpg)](before/service-new-dark-390.jpg) | [![Добавление услуги, после, тёмная, 390](after/service-new-dark-390.jpg)](after/service-new-dark-390.jpg) |

В общей секции было трудно отличить настройки времени от цен и назначений. Теперь у связанных полей есть отдельные заголовки и карточки. Сохранены категория, пробное посещение, диапазон цен, вместимость группы и переход к созданию сеанса для сохранённой услуги.

## Карточка услуги

`settings/services?branch=1&service_info=1`

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая, 1440 | [![Карточка услуги, до, светлая, 1440](before/service-drawer-light-1440.jpg)](before/service-drawer-light-1440.jpg) | [![Карточка услуги, после, светлая, 1440](after/service-drawer-light-1440.jpg)](after/service-drawer-light-1440.jpg) |
| Светлая, 390 | [![Карточка услуги, до, светлая, 390](before/service-drawer-light-390.jpg)](before/service-drawer-light-390.jpg) | [![Карточка услуги, после, светлая, 390](after/service-drawer-light-390.jpg)](after/service-drawer-light-390.jpg) |
| Тёмная, 1440 | [![Карточка услуги, до, тёмная, 1440](before/service-drawer-dark-1440.jpg)](before/service-drawer-dark-1440.jpg) | [![Карточка услуги, после, тёмная, 1440](after/service-drawer-dark-1440.jpg)](after/service-drawer-dark-1440.jpg) |
| Тёмная, 390 | [![Карточка услуги, до, тёмная, 390](before/service-drawer-dark-390.jpg)](before/service-drawer-dark-390.jpg) | [![Карточка услуги, после, тёмная, 390](after/service-drawer-dark-390.jpg)](after/service-drawer-dark-390.jpg) |

В карточке «Пилатес на реформере» раньше было видно имя исполнителя без статуса онлайн-записи. В сводке появился формат. Под категорией и пространствами видны локация, исполнители и условия записи. Отдельная подсказка объясняет, что время здесь не проверяется. Вкладки, действия и возврат к списку остались в EntityDrawer.

## Приёмка

- [Сотрудник и услуга](../../../../test/catalog/studio_workplace_test.exs). Сотрудник без входа работает в двух местах, права на вход можно дать только в одном. Отмена сохраняет назначения. При отключении видимости услуги остались фото, цена, назначение и правило смены. Обе формы показывают действующее и будущее состояние при изменении видимости.
- Проверены единственный исполнитель, второй доступный исполнитель, скрытый сотрудник и скрытая категория. При одновременных параметрах создания и просмотра открывается одна форма без чужих ставок. Роли с доступом только к общему каталогу сервер не отдаёт список сотрудников и их число. Повторное ревью закрыло замечания по правам, смешанным параметрам и загрузке видимости.
- [Возврат к карточке](../../../../test/catalog/shared_catalog_test.exs) проверен для локальной и общей услуги с поиском. Ссылки на известные объекты открывают соответствующие карточки. Обзор онлайн-записи без идентификатора проблемного объекта сохраняет переход к списку. Диагностика конкретной даты относится к [этапу 6](../../../../docs/specs/cabinet-ux-spec.md#s06).
- Прошли 91 профильный тест, 12 дополнительных тестов и [браузерный сценарий фотографии](../../../../test/browser/staff_photo_test.exs). Форматирование изменённых файлов, компиляция со строгими предупреждениями, матрица CI и проверка пробелов прошли. Изменяемые фикстуры создавались в `ritmica_test`.
- В Chrome на демо без сохранения данных пройдены 12 сценариев на двух ширинах в обеих темах. Проверены длинный ввод, пустая выдача, обязательное имя, смена роли, вместимость группы, отмена и повторное открытие, фокус, Tab, Shift+Tab, Enter, стрелки, Escape, перезагрузка карточки и сохранение поиска. При повторении дождались обработки смены локации перед выбором роли.
- Ещё 16 проверок охватили оглавление сотрудника, переключатели, границы формы и загрузку портрета на 899 и 900 px при обычном размере текста и на 390 и 900 px при 150%. На телефоне при увеличенном тексте исправлено переполнение выбора сотрудника. Снимки сделаны после загрузки фотографии. Скрипты разового обхода Chrome не входят в репозиторий.

### Команды

```bash
export MIX_ENV=test POSTGRES_PORT=32768 POSTGRES_DB=ritmica_test
mix compile --warnings-as-errors
elixir scripts/test_groups.exs matrix
mix test --max-cases 1 test/catalog/{branch_settings,shared_catalog,staff_profile,studio_workplace,editor_fields,service_spaces}_test.exs test/workplace/{network_workspace,workspace_catalog,entity_navigation,visual_rules}_test.exs
mix test --max-cases 1 test/workplace/owner_setup_test.exs test/catalog/space_editor_test.exs test/channels/master_pro_acceptance_test.exs test/channels/public_branch_paths_test.exs:894
docker compose stop app
RITMICA_BROWSER=1 mix test test/browser/staff_photo_test.exs
unset MIX_ENV POSTGRES_PORT POSTGRES_DB
./scripts/demo.sh
```
