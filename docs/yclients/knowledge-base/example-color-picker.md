# Пример YCLIENTS. Тема кабинета, журнал и клиентский виджет

Проверено 3 декабря 2026 года. Источники — официальная справка и публичный коммит `2462fb8168f02efca7d5364e1c71309eaaa8d4d5`. Ниже отмечены реализованные части демо, возможности SDK и наше предложение для «Ritmica». [Репозиторий на проверенном коммите](https://github.com/yclients/example-plugin-frontend/tree/2462fb8168f02efca7d5364e1c71309eaaa8d4d5) · [Каталог примеров YCLIENTS](https://support.yclients.ru/67-833-834-897--primery-plaginov-dlya-yclients/)

## Что есть в публичном репозитории

Справка иллюстрирует архитектуру тремя модулями — **настройкой темы, применением в кабинете и применением в виджете**. В публичном коммите четыре других пакета. Из тематических частей есть редактор с живым превью. [Схема из справки](https://support.yclients.ru/67-833-835-841-912--kommunikaciya-mezhdu-host-prilozheniem-i-plaginom/) · [Проверенный contract.json](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/contract.json)

| Пакет | Поверхность и область | Что показывает |
| --- | --- | --- |
| `color-picker-erp-settings` | ERP, `plugin-settings` | Редактор с цветовым вводом и встроенным клиентским превью. [Исходники](https://github.com/yclients/example-plugin-frontend/tree/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/apps/color-picker-erp-settings) |
| `widget-masters-promo` | Виджет, `root` | После готовности приложения добавляет в карточки выбранных специалистов ссылки на их портфолио. В контракте имя пакета отличается от названия папки `masters-promo`. [Руководство](https://support.yclients.ru/67-833-835-899-944-946--testovyj-plagin-vidzheta-masters-promo/) · [Исходники сервиса](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/apps/masters-promo/src/services/masters.ts) |
| `client-loyalty-card` | ERP, `erp-visit-modal-client-details` | Показывает пример карточки внешней лояльности в данных клиента. Баланс и реквизиты демонстрационные. [Компонент](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/apps/client-loyalty-card/src/app.vue) |
| `timetable-record-client-name` | ERP, `erp-timetable-controls` и `erp-timetable-record-client-name` | Контрол видимости и текст внутри карточки визита. Получает части имени и ID контейнера от хоста. Контрол отправляет `update` с флагом видимости. Карточка реагирует на этот флаг. [Описание](https://support.yclients.ru/67-833-835-845-951-950--plagin-otobrazheniya-imeni-klienta-timetable-record-client-name/) · [Рендереры](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/apps/timetable-record-client-name/src/configs/plugin-renderers.ts) |

**Лицензии.** Публичный список репозиториев `yclients` на дату проверки показывал один репозиторий. Его README указывает приватную лицензию YCLIENTS, а документация предлагает пример как шаблон в их процессе разработки плагинов. Разрешение на поставку этого кода внутри «Ritmica» не удалось подтвердить. Публичный npm-пакет `@test_entry_user/widget-api` 0.0.2 опубликован без поля `license`, а в архиве версии отсутствует лицензионный файл. Имена `@yclients-configs/vite`, `@yclients-plugins/utils` и `@yclients-plugins/api` не разрешились в публичном npm. Для кода базовых React-компонентов есть MIT-исходники shadcn/ui. [Список репозиториев](https://api.github.com/users/yclients/repos?per_page=100) · [Лицензия примера](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/README.md#лицензия) · [Жизненный цикл шаблона](https://support.yclients.ru/67-833-834-838--zhiznennyj-cikl-plagina/) · [Метаданные Widget API](https://registry.npmjs.org/@test_entry_user%2Fwidget-api/0.0.2) · [MIT shadcn/ui](https://github.com/shadcn-ui/ui/blob/main/LICENSE.md)

## Как устроен редактор цвета

1. **Хост выделяет точку для настроек.** Пакет читает области из контракта, подписывается на готовность и получает `containerId` и адрес превью `payload.iframeUrl`. Приложение Vue монтируется в предоставленный контейнер и отправляет сигнал готовности по идентификатору экземпляра. Локальный тестовый хост использует подготовленный адрес с `mocked=true`. [Монтаж в ERP](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/apps/color-picker-erp-settings/src/plugin.ts) · [Локальный хост](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/apps/color-picker-erp-settings/src/host.ts)
2. **Редактор хранит рабочую карту изменений.** Интерфейс показывает пять строк ввода и рядом реальный сценарий записи в iframe. Неизменившееся значение не вызывает отправку сообщения. Ключи `color_bg`, `color_text_black`, `color_primary`, `color_white` и `color_stroke_primary` относятся к фону, основному тексту, акценту, поверхностям и рамке. У строки есть действие сброса. [Компонент редактора](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/apps/color-picker-erp-settings/src/app.vue) · [Список пяти ключей](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/apps/color-picker-erp-settings/src/constants/color-tokens.ts)
3. **Превью получает накопленную карту.** Сообщение `postMessage` содержит `type = color_tokens_map` и `data` с парами ключ–цвет. Получатель — окно конкретного iframe. `targetOrigin` строится из адреса iframe. В проверенном репозитории видна отправляющая сторона. Код получателя, сохранение темы на сервер и её применение к журналу этим коммитом не подтверждаются. [Код отправителя](https://github.com/yclients/example-plugin-frontend/blob/2462fb8168f02efca7d5364e1c71309eaaa8d4d5/apps/color-picker-erp-settings/src/app.vue)
4. **Widget API предоставляет отдельную настройку.** Руководство по кастомизации вызывает `setColorTokens` после `host:root:ready`. API классифицирует этот вызов как `OneTime`. Непрерывное обновление iframe-демо и однократная конфигурация публичного виджета — два независимо описанных контракта. Список токенов SDK помечен как обновляемый. [Плагин кастомизации](https://support.yclients.ru/67-833-835-899-944-945--plagin-kastomizacii/) · [Метод](https://support.yclients.ru/67-833-835-899-920-935-939--setcolortokens/) · [Актуальность токенов](https://support.yclients.ru/67-833-835-899-920-928-929--ewapicolortokentype/)

## Вариант темы журнала и публичной записи для «Ritmica»

| Решение | Рабочий вариант |
| --- | --- |
| Редактор | Экран настроек филиала предлагает акцент, фон, поверхность, текст и границы. Рядом можно переключить два предпросмотра: журнал на фиктивных записях и клиентский шаг выбора времени |
| Общий контракт темы | Сервер хранит опубликованную ревизию и типизированный перечень разрешённых значений. Черновик начинается с последней опубликованной темы. Сброс удаляет переопределение и возвращает значение по умолчанию |
| Раздельный рендеринг | Кабинет и клиентская запись используют разные компоненты, роли и навигацию. Общие семантические токены связывают их визуально. У журнала могут быть собственные цвета статусов, которые публичный интерфейс не использует |
| Превью и публикация | Изменения черновика влияют на предпросмотр. «Опубликовать» обновляет ревизию для филиала. Если нужен iframe, он получает тему и синтетические данные. В сообщениях проверяются адрес, окно-источник и структура |
| Точки встраивания | В кабинете начать с индикатора статуса на визите и блока сведений о клиенте. В публичной форме — с промоблока перед услугами и ссылки на портфолио конкретного мастера. Хост контролирует отрисовку и выдаёт минимальный контекст |

Эскиз оригинального контракта «Ritmica» с общими значениями и переопределением одной поверхности.

```json
{
  "revision": 3,
  "base": {
    "accent": "#275743",
    "onAccent": "#FFFFFF",
    "canvas": "#F7FAF8",
    "surface": "#FFFFFF",
    "text": "#16261F",
    "border": "#CDD8D0"
  },
  "booking": {
    "accent": "#2E5C91",
    "onAccent": "#FFFFFF"
  }
}
```

Кабинет использует `base`. Публичная запись накладывает разрешённые значения `booking` на те же базовые токены. В React тему можно провести через CSS custom properties и семантические переменные shadcn/ui. Для превью в iframe достаточно версионированных сообщений `preview.ready`, `preview.theme.apply` и `preview.theme.applied` с идентификатором запроса. Публикация проходит отдельной серверной операцией с проверкой прав. [Тематизация shadcn/ui](https://ui.shadcn.com/docs/theming)

### Критерии первого прототипа

- Акцент виден в обоих предпросмотрах после правки. Публичная страница реального посетителя меняется после публикации.
- Сброс возвращает значения по умолчанию. При конкурентном изменении администратор видит конфликт версии.
- Недопустимые токены, неверные цвета и недостаточный контраст выявляются до публикации. Цвет статуса сопровождается текстом или значком.
- При смене филиала его черновик и публичные параметры применяются отдельно. Изолированное превью получает только тему и демонстрационный контекст.
- Ошибка превью и отсутствующая вставка не мешают основной записи. После обновления клиентской страницы загружается опубликованная ревизия.

Связанный справочник содержит места встраивания, события хоста, манифесты и партнёрский жизненный цикл. [Плагины и их контракты](plugins.md)
