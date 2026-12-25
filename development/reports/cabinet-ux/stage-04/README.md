# Этап 4 · Компания, локации и пространства

25 декабря 2026 · [ТЗ и приёмка](../../../../docs/specs/cabinet-ux-spec.md#s04) · [Все этапы](../README.md) · [Образец Ritmica](../../../design/cabinet-ux.pen) · [V20–25](../../../design/vivacrm/vivacrm-map.pen)

## Что изменилось

- [Профиль и список](../../../../lib/ritmica_web/live/studio/branch_section.html.heex) разделяют название компании, контакты локации и постоянный адрес. Публичная страница использует название компании, когда собственного названия нет. Ссылка на контакты учитывает право редактирования выбранной локации. Реквизиты остаются у администратора платформы.
- [Карточка поддомена](../../../../lib/ritmica_web/live/permanent_address_card.ex) у владельца Pro переехала из списка мест в профиль. Прежние потребители — настройки Master и кабинет оператора. Подключение адреса само по себе не подтверждает возможность записаться. Статус конкретной страницы относится к этапу 6.
- В списке видны адрес, часовой пояс, отметка текущего места и число пространств. Действие «В журнал» зависит от прав и доступных для работы мест. Для списка используются уже загруженные сведения.
- В [форме локации](../../../../lib/ritmica_web/live/studio/branch_fields.html.heex) адрес и часовой пояс идут перед ориентирами. [Рабочие часы](../../../../lib/ritmica_web/components/weekly_hours.ex) объединены в будни и выходные с независимым выбором дней. Порядок разделов и компоненты карты, описания и фотографий сохранены.
- [Редактор пространства](../../../../lib/ritmica_web/live/studio/space_editor.html.heex) открывается внутри текущей формы. «Свернуть» оставляет черновик. «Отменить правки пространства» убирает новое пространство или возвращает сохранённые значения существующего. При исчезновении строки фокус возвращается к добавлению. Параметры, назначения и часы с временными закрытиями разделены.
- В [оглавлении](../../../../priv/static/workplace.js) и [обработчике ошибок](../../../../priv/static/workplace/editors.js) переход к скрытому полю подключён для формы локации. Сохранены обработчики записи данных. Факты и правила чтения расписания, публичная витрина, основной сайдбар и редакторы визитов не менялись.

В [VT02](../../../vivacrm/Экраны/02-создание-филиала/README.md) и V21–22 использовали порядок заполнения формы и навигацию к проблемному разделу. В [VT10](../../../vivacrm/Экраны/10-рабочие-экраны/README.md) и V20, V23–25 ориентировались на разделение компании и мест. Дополнительные поля VivaCRM не переносились.

## Приёмка и проверки

- [Сеть и доступ](../../../../test/workplace/network_workspace_test.exs) — оба входа открывают одну форму, ограниченная роль не получает чужие места или полномочия владельца. Проверены пустой список и отрисовка 80 строк с длинными названиями. В Chrome прямой вход демоадминистратора в профиль компании и общий список отклонён.
- [Сценарий Chrome](../../../../test/browser/studio_location_forms.mjs) — скрытые часы, ошибка адреса, выбор дня, обязательная вместимость, Tab и Shift+Tab, Enter, Escape, повторное открытие, отмена пространства и фокус. Из «Начала работы» отмена сохраняет выбранную локацию, создание выбирает новую с `via=setup`. После Back и сохранения редактирования локации и пространства нет второго шага в истории. [Фикстура](../../../../test/browser/workplace_test.exs) сверяет адрес и часы исходной локации и прежний визит.
- Повторное ревью подтвердило исправления возврата фокуса после удаления черновика и двойного перехода после сохранения. Для выхода использован уже существующий диалог с сохранением, продолжением и сбросом.
- 147 профильных тестов прошли. Восемь браузерных сценариев прошли по итогам нескольких прогонов. Шесть прежних сценариев прошли в общем запуске, новый сценарий после исправления повторён отдельно. Проверка перехода к языкам онлайн-записи один раз превысила таймаут, при отдельном повторе прошла без правок. Форматирование, компиляция со строгими предупреждениями, матрица CI и проверка пробелов прошли.
- Ширины 390, 760, 1024 и 1440 px при размере текста 100%, 150% и 200% проверены в Chrome по ширине документа и рабочей области. Горизонтального переполнения не обнаружено. Демо пересобрано, `/health/ready` вернул `ready`.
- На обеих сериях кадров есть временная «Студия у парка». При подготовке исходных кадров демо создало её с залом по умолчанию. После сравнения тестовое место, зал и автоматические привязки удалены. В базе и в Chrome проверены две исходные локации. История аудита сохранена.

Запускать последовательно, на время браузерных проверок освобождать порт 4000.

```bash
export MIX_ENV=test POSTGRES_PORT=32768 POSTGRES_DB=ritmica_test
mix format --check-formatted
mix compile --warnings-as-errors
elixir scripts/test_groups.exs matrix
mix test --max-cases 1 test/catalog/{branch_settings,service_spaces,editor_fields,studio_workplace,spaces,space_editor}_test.exs test/workplace/{owner_setup,network_workspace,workspace_catalog,workplace_access,visual_rules,entity_navigation}_test.exs test/channels/{permanent_address_card_live,master_pro_acceptance,publication_workplace}_test.exs
docker compose stop app
RITMICA_BROWSER=1 mix test test/browser/owner_setup_test.exs test/browser/workplace_test.exs
RITMICA_BROWSER=1 mix test test/browser/workplace_test.exs:98
RITMICA_BROWSER=1 mix test test/browser/public_booking_test.exs:7
./scripts/demo.sh
git diff --check
```

## Визуальная проверка

Исходная сборка — `23638243`. Обе серии сняты в Chrome на локальном демо, в Pro от лица владельца «Ритмика · Движение». Выбрана локация «Центр». Данные синтетические. Пути указаны относительно `/panel/companies/1/`. Размеры окна 1440×900 и 390×844, масштаб 1. Ссылки открывают оригиналы.

### Профиль компании

`network/settings/profile?branch=1`. В прежней форме было только название. Теперь рядом с ним можно проверить, на какие данные распространяется изменение и где редактировать сведения отдельного места.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![Профиль компании · до](before/company-light-1440.jpg)](before/company-light-1440.jpg) | [![Профиль компании · после](after/company-light-1440.jpg)](after/company-light-1440.jpg) |
| Светлая · 390 | [![Профиль компании · до](before/company-light-390.jpg)](before/company-light-390.jpg) | [![Профиль компании · после](after/company-light-390.jpg)](after/company-light-390.jpg) |
| Тёмная · 1440 | [![Профиль компании · до](before/company-dark-1440.jpg)](before/company-dark-1440.jpg) | [![Профиль компании · после](after/company-dark-1440.jpg)](after/company-dark-1440.jpg) |
| Тёмная · 390 | [![Профиль компании · до](before/company-dark-390.jpg)](before/company-dark-390.jpg) | [![Профиль компании · после](after/company-dark-390.jpg)](after/company-dark-390.jpg) |

### Локации

`network/locations?branch=1`. На телефоне сведения о поддомене занимали почти весь экран. Теперь список начинается с мест, а ссылка с количеством пространств по-прежнему открывает редактор выбранного места.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![Локации · до](before/locations-light-1440.jpg)](before/locations-light-1440.jpg) | [![Локации · после](after/locations-light-1440.jpg)](after/locations-light-1440.jpg) |
| Светлая · 390 | [![Локации · до](before/locations-light-390.jpg)](before/locations-light-390.jpg) | [![Локации · после](after/locations-light-390.jpg)](after/locations-light-390.jpg) |
| Тёмная · 1440 | [![Локации · до](before/locations-dark-1440.jpg)](before/locations-dark-1440.jpg) | [![Локации · после](after/locations-dark-1440.jpg)](after/locations-dark-1440.jpg) |
| Тёмная · 390 | [![Локации · до](before/locations-dark-390.jpg)](before/locations-dark-390.jpg) | [![Локации · после](after/locations-dark-390.jpg)](after/locations-dark-390.jpg) |

### Добавление локации

`network/locations?add_branch=1&branch=1`. Единая форма из шапки и бокового меню. Сохранены четыре раздела и действующие поля.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![Добавление локации · до](before/location-new-light-1440.jpg)](before/location-new-light-1440.jpg) | [![Добавление локации · после](after/location-new-light-1440.jpg)](after/location-new-light-1440.jpg) |
| Светлая · 390 | [![Добавление локации · до](before/location-new-light-390.jpg)](before/location-new-light-390.jpg) | [![Добавление локации · после](after/location-new-light-390.jpg)](after/location-new-light-390.jpg) |
| Тёмная · 1440 | [![Добавление локации · до](before/location-new-dark-1440.jpg)](before/location-new-dark-1440.jpg) | [![Добавление локации · после](after/location-new-dark-1440.jpg)](after/location-new-dark-1440.jpg) |
| Тёмная · 390 | [![Добавление локации · до](before/location-new-dark-390.jpg)](before/location-new-dark-390.jpg) | [![Добавление локации · после](after/location-new-dark-390.jpg)](after/location-new-dark-390.jpg) |

### Пропущен адрес

`network/locations?add_branch=1&branch=1`. Введено название «Студия у парка», адрес оставлен пустым. Показано состояние после попытки создания.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![Пропущен адрес · до](before/address-error-light-1440.jpg)](before/address-error-light-1440.jpg) | [![Пропущен адрес · после](after/address-error-light-1440.jpg)](after/address-error-light-1440.jpg) |
| Светлая · 390 | [![Пропущен адрес · до](before/address-error-light-390.jpg)](before/address-error-light-390.jpg) | [![Пропущен адрес · после](after/address-error-light-390.jpg)](after/address-error-light-390.jpg) |
| Тёмная · 1440 | [![Пропущен адрес · до](before/address-error-dark-1440.jpg)](before/address-error-dark-1440.jpg) | [![Пропущен адрес · после](after/address-error-dark-1440.jpg)](after/address-error-dark-1440.jpg) |
| Тёмная · 390 | [![Пропущен адрес · до](before/address-error-dark-390.jpg)](before/address-error-dark-390.jpg) | [![Пропущен адрес · после](after/address-error-dark-390.jpg)](after/address-error-dark-390.jpg) |

### Пространства локации

`settings/spaces?branch=1`. Список с одним действующим залом. Настройки относятся к текущей локации.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![Пространства локации · до](before/spaces-light-1440.jpg)](before/spaces-light-1440.jpg) | [![Пространства локации · после](after/spaces-light-1440.jpg)](after/spaces-light-1440.jpg) |
| Светлая · 390 | [![Пространства локации · до](before/spaces-light-390.jpg)](before/spaces-light-390.jpg) | [![Пространства локации · после](after/spaces-light-390.jpg)](after/spaces-light-390.jpg) |
| Тёмная · 1440 | [![Пространства локации · до](before/spaces-dark-1440.jpg)](before/spaces-dark-1440.jpg) | [![Пространства локации · после](after/spaces-dark-1440.jpg)](after/spaces-dark-1440.jpg) |
| Тёмная · 390 | [![Пространства локации · до](before/spaces-dark-390.jpg)](before/spaces-dark-390.jpg) | [![Пространства локации · после](after/spaces-dark-390.jpg)](after/spaces-dark-390.jpg) |

### Новое пространство

`settings/spaces?branch=1`. Открыто кнопкой «Добавить пространство». Редактор находится внутри родительской формы.

| Тема и ширина | До | После |
| --- | --- | --- |
| Светлая · 1440 | [![Новое пространство · до](before/space-new-light-1440.jpg)](before/space-new-light-1440.jpg) | [![Новое пространство · после](after/space-new-light-1440.jpg)](after/space-new-light-1440.jpg) |
| Светлая · 390 | [![Новое пространство · до](before/space-new-light-390.jpg)](before/space-new-light-390.jpg) | [![Новое пространство · после](after/space-new-light-390.jpg)](after/space-new-light-390.jpg) |
| Тёмная · 1440 | [![Новое пространство · до](before/space-new-dark-1440.jpg)](before/space-new-dark-1440.jpg) | [![Новое пространство · после](after/space-new-dark-1440.jpg)](after/space-new-dark-1440.jpg) |
| Тёмная · 390 | [![Новое пространство · до](before/space-new-dark-390.jpg)](before/space-new-dark-390.jpg) | [![Новое пространство · после](after/space-new-dark-390.jpg)](after/space-new-dark-390.jpg) |
