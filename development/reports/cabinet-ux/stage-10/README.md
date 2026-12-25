# Этап 10 · Лояльность

25.12.2026 · feat/cabinet-ux · b50ce550 → 6687c194 · [ТЗ](../../../../docs/specs/cabinet-ux-spec.md#s10) · [Реестр](../README.md)

Владелец Pro, Main, тестовая компания Chrome, клиент Client. Снимки из отдельных транзакций на одинаковой фикстуре. Время выдачи соответствует моменту прогона. Для сравнения использованы свежие кадры вместо демо. Пути ниже относительно /panel/companies/{org}/ с branch={branch}.

В [Pen](../../../design/cabinet-ux.pen) повторены [состояния](../stage-01/mockups/lKT6v.webp) и [длинная форма](../stage-01/mockups/F65MTT.webp). Ориентиры V11, V37, V39, V41 и D21–29. В [FinanceLive](../../../../lib/ritmica_web/live/finance/finance_live.ex) и [шаблоне](../../../../lib/ritmica_web/live/finance/finance_live.html.heex) используются AdminFields, FilterBar, DataTable, ServicePicker, EntityDrawer и History. [Перенос заголовка](../../../../priv/static/workplace/compact-lists.css) ограничен шапкой выдачи и видов. [GrowthLive](../../../../lib/ritmica_web/live/growth/growth_live.html.heex) поясняет действующие правила Pricing и CRM.

## Виды абонементов

`finance/types?kind=pass`

| Окно | До | После |
|---|---|---|
| Светлая 1440 | [![До](before/passes-light-1440.jpg)](before/passes-light-1440.jpg) | [![После](after/passes-light-1440.jpg)](after/passes-light-1440.jpg) |
| Светлая 390 | [![До](before/passes-light-390.jpg)](before/passes-light-390.jpg) | [![После](after/passes-light-390.jpg)](after/passes-light-390.jpg) |
| Тёмная 1440 | [![До](before/passes-dark-1440.jpg)](before/passes-dark-1440.jpg) | [![После](after/passes-dark-1440.jpg)](after/passes-dark-1440.jpg) |
| Тёмная 390 | [![До](before/passes-dark-390.jpg)](before/passes-dark-390.jpg) | [![После](after/passes-dark-390.jpg)](after/passes-dark-390.jpg) |

Вместо неоднозначного создания абонемента предлагается создать вид. Ссылка ведёт в выданные абонементы этой локации.

## Виды сертификатов

`finance/types?kind=certificate`

| Окно | До | После |
|---|---|---|
| Светлая 1440 | [![До](before/certificates-light-1440.jpg)](before/certificates-light-1440.jpg) | [![После](after/certificates-light-1440.jpg)](after/certificates-light-1440.jpg) |
| Светлая 390 | [![До](before/certificates-light-390.jpg)](before/certificates-light-390.jpg) | [![После](after/certificates-light-390.jpg)](after/certificates-light-390.jpg) |
| Тёмная 1440 | [![До](before/certificates-dark-1440.jpg)](before/certificates-dark-1440.jpg) | [![После](after/certificates-dark-1440.jpg)](after/certificates-dark-1440.jpg) |
| Тёмная 390 | [![До](before/certificates-dark-390.jpg)](before/certificates-dark-390.jpg) | [![После](after/certificates-dark-390.jpg)](after/certificates-dark-390.jpg) |

Можно открыть выданные сертификаты и вернуться через настройки. Поиск, сортировка и страницы каждого списка сохраняются отдельно.

## Новый вид абонемента

`finance/types?kind=pass → создание`

| Окно | До | После |
|---|---|---|
| Светлая 1440 | [![До](before/passes-form-light-1440.jpg)](before/passes-form-light-1440.jpg) | [![После](after/passes-form-light-1440.jpg)](after/passes-form-light-1440.jpg) |
| Светлая 390 | [![До](before/passes-form-light-390.jpg)](before/passes-form-light-390.jpg) | [![После](after/passes-form-light-390.jpg)](after/passes-form-light-390.jpg) |
| Тёмная 1440 | [![До](before/passes-form-dark-1440.jpg)](before/passes-form-dark-1440.jpg) | [![После](after/passes-form-dark-1440.jpg)](after/passes-form-dark-1440.jpg) |
| Тёмная 390 | [![До](before/passes-form-dark-390.jpg)](before/passes-form-dark-390.jpg) | [![После](after/passes-form-dark-390.jpg)](after/passes-form-dark-390.jpg) |

Услуги идут после основных сведений. Пояснение об уже выданных экземплярах видно до ввода условий.

## Новый вид сертификата

`finance/types?kind=certificate → создание`

| Окно | До | После |
|---|---|---|
| Светлая 1440 | [![До](before/certificates-form-light-1440.jpg)](before/certificates-form-light-1440.jpg) | [![После](after/certificates-form-light-1440.jpg)](after/certificates-form-light-1440.jpg) |
| Светлая 390 | [![До](before/certificates-form-light-390.jpg)](before/certificates-form-light-390.jpg) | [![После](after/certificates-form-light-390.jpg)](after/certificates-form-light-390.jpg) |
| Тёмная 1440 | [![До](before/certificates-form-dark-1440.jpg)](before/certificates-form-dark-1440.jpg) | [![После](after/certificates-form-dark-1440.jpg)](after/certificates-form-dark-1440.jpg) |
| Тёмная 390 | [![До](before/certificates-form-dark-390.jpg)](before/certificates-form-dark-390.jpg) | [![После](after/certificates-form-dark-390.jpg)](after/certificates-form-dark-390.jpg) |

Название формы отделяет вид от выдачи. Услуги, номинал, срок и ограничения собраны по смыслу.

## Выданные абонементы

`finance/passes`

| Окно | До | После |
|---|---|---|
| Светлая 1440 | [![До](before/passes-issued-light-1440.jpg)](before/passes-issued-light-1440.jpg) | [![После](after/passes-issued-light-1440.jpg)](after/passes-issued-light-1440.jpg) |
| Светлая 390 | [![До](before/passes-issued-light-390.jpg)](before/passes-issued-light-390.jpg) | [![После](after/passes-issued-light-390.jpg)](after/passes-issued-light-390.jpg) |
| Тёмная 1440 | [![До](before/passes-issued-dark-1440.jpg)](before/passes-issued-dark-1440.jpg) | [![После](after/passes-issued-dark-1440.jpg)](after/passes-issued-dark-1440.jpg) |
| Тёмная 390 | [![До](before/passes-issued-dark-390.jpg)](before/passes-issued-dark-390.jpg) | [![После](after/passes-issued-dark-390.jpg)](after/passes-issued-dark-390.jpg) |

Рядом с датой и остатком видно состояние. На телефоне действия переносятся под заголовок.

## Выданные сертификаты

`finance/certificates`

| Окно | До | После |
|---|---|---|
| Светлая 1440 | [![До](before/certificates-issued-light-1440.jpg)](before/certificates-issued-light-1440.jpg) | [![После](after/certificates-issued-light-1440.jpg)](after/certificates-issued-light-1440.jpg) |
| Светлая 390 | [![До](before/certificates-issued-light-390.jpg)](before/certificates-issued-light-390.jpg) | [![После](after/certificates-issued-light-390.jpg)](after/certificates-issued-light-390.jpg) |
| Тёмная 1440 | [![До](before/certificates-issued-dark-1440.jpg)](before/certificates-issued-dark-1440.jpg) | [![После](after/certificates-issued-dark-1440.jpg)](after/certificates-issued-dark-1440.jpg) |
| Тёмная 390 | [![До](before/certificates-issued-dark-390.jpg)](before/certificates-issued-dark-390.jpg) | [![После](after/certificates-issued-dark-390.jpg)](after/certificates-issued-dark-390.jpg) |

Остаток и состояние показаны отдельно. Истёкший срок имеет приоритет над остатком, как в фильтре.

## Абонемент

`finance/passes → №1`

| Окно | До | После |
|---|---|---|
| Светлая 1440 | [![До](before/passes-card-light-1440.jpg)](before/passes-card-light-1440.jpg) | [![После](after/passes-card-light-1440.jpg)](after/passes-card-light-1440.jpg) |
| Светлая 390 | [![До](before/passes-card-light-390.jpg)](before/passes-card-light-390.jpg) | [![После](after/passes-card-light-390.jpg)](after/passes-card-light-390.jpg) |
| Тёмная 1440 | [![До](before/passes-card-dark-1440.jpg)](before/passes-card-dark-1440.jpg) | [![После](after/passes-card-dark-1440.jpg)](after/passes-card-dark-1440.jpg) |
| Тёмная 390 | [![До](before/passes-card-dark-390.jpg)](before/passes-card-dark-390.jpg) | [![После](after/passes-card-dark-390.jpg)](after/passes-card-dark-390.jpg) |

Виден владелец, дата выдачи, состояние, остаток и срок. История открывается из той же панели.

## Сертификат

`finance/certificates → №1`

| Окно | До | После |
|---|---|---|
| Светлая 1440 | [![До](before/certificates-card-light-1440.jpg)](before/certificates-card-light-1440.jpg) | [![После](after/certificates-card-light-1440.jpg)](after/certificates-card-light-1440.jpg) |
| Светлая 390 | [![До](before/certificates-card-light-390.jpg)](before/certificates-card-light-390.jpg) | [![После](after/certificates-card-light-390.jpg)](after/certificates-card-light-390.jpg) |
| Тёмная 1440 | [![До](before/certificates-card-dark-1440.jpg)](before/certificates-card-dark-1440.jpg) | [![После](after/certificates-card-dark-1440.jpg)](after/certificates-card-dark-1440.jpg) |
| Тёмная 390 | [![До](before/certificates-card-dark-390.jpg)](before/certificates-card-dark-390.jpg) | [![После](after/certificates-card-dark-390.jpg)](after/certificates-card-dark-390.jpg) |

Получатель и оформивший сотрудник разделены. BenefitCard не сообщает покупателя и подтверждение доставки. Выдача не доказывает получение письма.

## Персональные скидки

`crm/loyalty`

| Окно | До | После |
|---|---|---|
| Светлая 1440 | [![До](before/discount-light-1440.jpg)](before/discount-light-1440.jpg) | [![После](after/discount-light-1440.jpg)](after/discount-light-1440.jpg) |
| Светлая 390 | [![До](before/discount-light-390.jpg)](before/discount-light-390.jpg) | [![После](after/discount-light-390.jpg)](after/discount-light-390.jpg) |
| Тёмная 1440 | [![До](before/discount-dark-1440.jpg)](before/discount-dark-1440.jpg) | [![После](after/discount-dark-1440.jpg)](after/discount-dark-1440.jpg) |
| Тёмная 390 | [![До](before/discount-dark-390.jpg)](before/discount-dark-390.jpg) | [![После](after/discount-dark-390.jpg)](after/discount-dark-390.jpg) |

Пояснены условия применения к клиенту и услуге и выбор более выгодной акции.

## Правило скидки

`crm/loyalty → добавление`

| Окно | До | После |
|---|---|---|
| Светлая 1440 | [![До](before/discount-form-light-1440.jpg)](before/discount-form-light-1440.jpg) | [![После](after/discount-form-light-1440.jpg)](after/discount-form-light-1440.jpg) |
| Светлая 390 | [![До](before/discount-form-light-390.jpg)](before/discount-form-light-390.jpg) | [![После](after/discount-form-light-390.jpg)](after/discount-form-light-390.jpg) |
| Тёмная 1440 | [![До](before/discount-form-dark-1440.jpg)](before/discount-form-dark-1440.jpg) | [![После](after/discount-form-dark-1440.jpg)](after/discount-form-dark-1440.jpg) |
| Тёмная 390 | [![До](before/discount-form-dark-390.jpg)](before/discount-form-dark-390.jpg) | [![После](after/discount-form-dark-390.jpg)](after/discount-form-dark-390.jpg) |

Пояснены ноль, приоритет и последовательное применение совместимых процентов.

## Бонусы

`crm/bonuses`

| Окно | До | После |
|---|---|---|
| Светлая 1440 | [![До](before/bonus-light-1440.jpg)](before/bonus-light-1440.jpg) | [![После](after/bonus-light-1440.jpg)](after/bonus-light-1440.jpg) |
| Светлая 390 | [![До](before/bonus-light-390.jpg)](before/bonus-light-390.jpg) | [![После](after/bonus-light-390.jpg)](after/bonus-light-390.jpg) |
| Тёмная 1440 | [![До](before/bonus-dark-1440.jpg)](before/bonus-dark-1440.jpg) | [![После](after/bonus-dark-1440.jpg)](after/bonus-dark-1440.jpg) |
| Тёмная 390 | [![До](before/bonus-dark-390.jpg)](before/bonus-dark-390.jpg) | [![После](after/bonus-dark-390.jpg)](after/bonus-dark-390.jpg) |

Указаны основание начисления, ограничение на повтор и расчёт баланса.

## Приёмка

Принято в тестовом окружении. [LiveView](../../../../test/payments/finance_workplace_test.exs) сопоставил действующий и истёкший абонементы, частичный зачёт сертификата (500 ₽ минус 400 ₽, остаток 100 ₽). После просмотра и фильтра история и остаток совпали. Проверены возврат к истёкшим после поиска из 120 букв, другая локация и роль без финансов. Условия вида применяются при выдаче. Связи с сегментами и отправки не добавлялись. Переход ведёт в реестр категории в текущей локации. Единого идентификатора исходного вида у обоих продуктов в реестре нет.

36 тестов прошли. [Chrome](../../../../test/browser/workplace.mjs) прошёл создание, первую ошибку, повторное открытие, отключение вида, переходы и соседние сценарии CRM и настроек. Список бонусов содержит 32 клиента. Проверены обе стороны границы 760/761. Первый прогон с немедленным Enter после смены ширины не дождался перехода. Итоговый тест открывает настройки клавиатурой, переходит к выдачам через Enter и после смены ширины возвращается мышью. Повторный Enter сразу после изменения ширины отдельно не подтверждён. Платежи и доставка вне тестовой среды не проверялись. Границы — 852 модуля, 11 420 связей, 0 исключений, циклов compile-connected нет.

```sh
export MIX_ENV=test POSTGRES_PORT=55439 POSTGRES_DB=ritmica_test
mix format --check-formatted
mix compile --warnings-as-errors
mix test test/payments/{shared_loyalty,finance_workplace}_test.exs test/growth/{growth_workplace,crm}_test.exs test/workplace/{entity_navigation,visual_rules}_test.exs
RITMICA_BROWSER=1 mix test --max-cases 1 test/browser/workplace_test.exs:226
node --check test/browser/workplace.mjs
elixir scripts/test_groups.exs matrix
mix run --no-start --no-compile scripts/boundaries.exs
mix xref graph --format cycles --label compile-connected --fail-above 0
git diff --check
```
