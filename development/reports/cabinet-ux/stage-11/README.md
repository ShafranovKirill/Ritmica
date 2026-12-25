# Этап 11 · Финансы и интеграции

25.12.2026 · feat/cabinet-ux · 58978cf1 → c4aab407 · [ТЗ](../../../../docs/specs/cabinet-ux-spec.md#s11) · [Реестр](../README.md)

Владелец Pro, Main, фикстура stage-seven-finance, услуга Pilates. Снимки Chrome с рабочей сборки в двух тестовых транзакциях. Номера записей и минуты создания меняются. Маршруты указаны относительно /panel/companies/{org}/. Обе темы на 1440×900 и 390×844.

Повторно использованы [Pen](../../../design/cabinet-ux.pen), [состояния](../stage-01/mockups/lKT6v.webp) и [форма](../stage-01/mockups/F65MTT.webp). Ориентиры V10, V17–18, V34–35, V40. [FinanceLive](../../../../lib/ritmica_web/live/finance/finance_live.html.heex) использует FilterBar, AdminFields и GroupSheet. [Payments](../../../../lib/ritmica/payments/queries.ex) ограничивает имена областью кассы и читает условия в момент оплаты. [GrowthLive](../../../../lib/ritmica_web/live/growth/growth_live.html.heex) использует SaladUI.Card и [проверку Analytics](../../../../lib/ritmica/analytics/conversions.ex). В [контракте](../../../../scripts/boundaries/policy.exs) добавлена только операция validate_connection/3 для существующего фасада Analytics.

## Касса

`finance/cash?branch={branch}`

| Окно | До | После |
|---|---|---|
| 1440 · Светлая | [![Касса · before](before/cash-light-1440.jpg)](before/cash-light-1440.jpg) | [![Касса · after](after/cash-light-1440.jpg)](after/cash-light-1440.jpg) |
| 1440 · Тёмная | [![Касса · before](before/cash-dark-1440.jpg)](before/cash-dark-1440.jpg) | [![Касса · after](after/cash-dark-1440.jpg)](after/cash-dark-1440.jpg) |
| 390 · Светлая | [![Касса · before](before/cash-light-390.jpg)](before/cash-light-390.jpg) | [![Касса · after](after/cash-light-390.jpg)](after/cash-light-390.jpg) |
| 390 · Тёмная | [![Касса · before](before/cash-dark-390.jpg)](before/cash-dark-390.jpg) | [![Касса · after](after/cash-dark-390.jpg)](after/cash-dark-390.jpg) |

Контрольный кадр. Период берётся по дате операции. Приход и возврат остались отдельными строками.

## Фильтры кассы

`finance/cash?branch={branch}`

| Окно | До | После |
|---|---|---|
| 1440 · Светлая | [![Фильтры кассы · before](before/filters-light-1440.jpg)](before/filters-light-1440.jpg) | [![Фильтры кассы · after](after/filters-light-1440.jpg)](after/filters-light-1440.jpg) |
| 1440 · Тёмная | [![Фильтры кассы · before](before/filters-dark-1440.jpg)](before/filters-dark-1440.jpg) | [![Фильтры кассы · after](after/filters-dark-1440.jpg)](after/filters-dark-1440.jpg) |
| 390 · Светлая | [![Фильтры кассы · before](before/filters-light-390.jpg)](before/filters-light-390.jpg) | [![Фильтры кассы · after](after/filters-light-390.jpg)](after/filters-light-390.jpg) |
| 390 · Тёмная | [![Фильтры кассы · before](before/filters-dark-390.jpg)](before/filters-dark-390.jpg) | [![Фильтры кассы · after](after/filters-dark-390.jpg)](after/filters-dark-390.jpg) |

Вместо ввода номеров клиент и сотрудник выбираются по имени. Номер последней операции различает совпадения. Список ограничен 51 вариантом на поле, поиск идёт по всей истории доступной кассы. В URL остаются идентификаторы.

## Платёж и визит

`finance/payments?branch={branch}&detail={attempt}`

| Окно | До | После |
|---|---|---|
| 1440 · Светлая | [![Платёж и визит · before](before/operation-light-1440.jpg)](before/operation-light-1440.jpg) | [![Платёж и визит · after](after/operation-light-1440.jpg)](after/operation-light-1440.jpg) |
| 1440 · Тёмная | [![Платёж и визит · before](before/operation-dark-1440.jpg)](before/operation-dark-1440.jpg) | [![Платёж и визит · after](after/operation-dark-1440.jpg)](after/operation-dark-1440.jpg) |
| 390 · Светлая | [![Платёж и визит · before](before/operation-light-390.jpg)](before/operation-light-390.jpg) | [![Платёж и визит · after](after/operation-light-390.jpg)](after/operation-light-390.jpg) |
| 390 · Тёмная | [![Платёж и визит · before](before/operation-dark-390.jpg)](before/operation-dark-390.jpg) | [![Платёж и визит · after](after/operation-dark-390.jpg)](after/operation-dark-390.jpg) |

Теперь видно, что 25 декабря оплатили визит на 1 января. Из 1 500 ₽ зачтены 400 ₽ сертификатом, получены 1 100 ₽, осталось 0 ₽. Скидки показываются по снимку визита, если применялись.

## Возврат

`finance/payments?branch={branch}&detail={attempt}`

| Окно | До | После |
|---|---|---|
| 1440 · Светлая | [![Возврат · before](before/operation-light-1440.jpg)](before/operation-light-1440.jpg) | [![Возврат · after](after/refund-light-1440.jpg)](after/refund-light-1440.jpg) |
| 1440 · Тёмная | [![Возврат · before](before/operation-dark-1440.jpg)](before/operation-dark-1440.jpg) | [![Возврат · after](after/refund-dark-1440.jpg)](after/refund-dark-1440.jpg) |
| 390 · Светлая | [![Возврат · before](before/operation-light-390.jpg)](before/operation-light-390.jpg) | [![Возврат · after](after/refund-light-390.jpg)](after/refund-light-390.jpg) |
| 390 · Тёмная | [![Возврат · before](before/operation-dark-390.jpg)](before/operation-dark-390.jpg) | [![Возврат · after](after/refund-dark-390.jpg)](after/refund-dark-390.jpg) |

На исходном кадре видна форма возврата внизу операции. После изменения показана прокрутка к той же форме. Доступно 1 000 ₽ после возврата 100 ₽. Условия взяты из доли исходного платежа.

## Чек

`finance/receipts?branch={branch}&detail={receipt}`

| Окно | До | После |
|---|---|---|
| 1440 · Светлая | [![Чек · before](before/receipt-light-1440.jpg)](before/receipt-light-1440.jpg) | [![Чек · after](after/receipt-light-1440.jpg)](after/receipt-light-1440.jpg) |
| 1440 · Тёмная | [![Чек · before](before/receipt-dark-1440.jpg)](before/receipt-dark-1440.jpg) | [![Чек · after](after/receipt-dark-1440.jpg)](after/receipt-dark-1440.jpg) |
| 390 · Светлая | [![Чек · before](before/receipt-light-390.jpg)](before/receipt-light-390.jpg) | [![Чек · after](after/receipt-light-390.jpg)](after/receipt-light-390.jpg) |
| 390 · Тёмная | [![Чек · before](before/receipt-dark-390.jpg)](before/receipt-dark-390.jpg) | [![Чек · after](after/receipt-dark-390.jpg)](after/receipt-dark-390.jpg) |

В карточке видна дата записи чека. Статус фискализации и ссылка на исходный платёж сохранены.

## Приём оплаты

`finance/checkout?branch={branch}`

| Окно | До | После |
|---|---|---|
| 1440 · Светлая | [![Приём оплаты · before](before/checkout-light-1440.jpg)](before/checkout-light-1440.jpg) | [![Приём оплаты · after](after/checkout-light-1440.jpg)](after/checkout-light-1440.jpg) |
| 1440 · Тёмная | [![Приём оплаты · before](before/checkout-dark-1440.jpg)](before/checkout-dark-1440.jpg) | [![Приём оплаты · after](after/checkout-dark-1440.jpg)](after/checkout-dark-1440.jpg) |
| 390 · Светлая | [![Приём оплаты · before](before/checkout-light-390.jpg)](before/checkout-light-390.jpg) | [![Приём оплаты · after](after/checkout-light-390.jpg)](after/checkout-light-390.jpg) |
| 390 · Тёмная | [![Приём оплаты · before](before/checkout-dark-390.jpg)](before/checkout-dark-390.jpg) | [![Приём оплаты · after](after/checkout-dark-390.jpg)](after/checkout-dark-390.jpg) |

Для пустого списка магазинов пояснена область работы. Переход к управлению проверяет payment_stores.

## Предоплата услуг

`settings/prepayment?branch={branch}`

| Окно | До | После |
|---|---|---|
| 1440 · Светлая | [![Предоплата услуг · before](before/prepayment-light-1440.jpg)](before/prepayment-light-1440.jpg) | [![Предоплата услуг · after](after/prepayment-light-1440.jpg)](after/prepayment-light-1440.jpg) |
| 1440 · Тёмная | [![Предоплата услуг · before](before/prepayment-dark-1440.jpg)](before/prepayment-dark-1440.jpg) | [![Предоплата услуг · after](after/prepayment-dark-1440.jpg)](after/prepayment-dark-1440.jpg) |
| 390 · Светлая | [![Предоплата услуг · before](before/prepayment-light-390.jpg)](before/prepayment-light-390.jpg) | [![Предоплата услуг · after](after/prepayment-light-390.jpg)](after/prepayment-light-390.jpg) |
| 390 · Тёмная | [![Предоплата услуг · before](before/prepayment-dark-390.jpg)](before/prepayment-dark-390.jpg) | [![Предоплата услуг · after](after/prepayment-dark-390.jpg)](after/prepayment-dark-390.jpg) |

Список поясняет общий охват предоплаты и процентов возврата.

## Правила услуги

`settings/prepayment?branch={branch}&detail={service}`

| Окно | До | После |
|---|---|---|
| 1440 · Светлая | [![Правила услуги · before](before/policy-light-1440.jpg)](before/policy-light-1440.jpg) | [![Правила услуги · after](after/policy-light-1440.jpg)](after/policy-light-1440.jpg) |
| 1440 · Тёмная | [![Правила услуги · before](before/policy-dark-1440.jpg)](before/policy-dark-1440.jpg) | [![Правила услуги · after](after/policy-dark-1440.jpg)](after/policy-dark-1440.jpg) |
| 390 · Светлая | [![Правила услуги · before](before/policy-light-390.jpg)](before/policy-light-390.jpg) | [![Правила услуги · after](after/policy-light-390.jpg)](after/policy-light-390.jpg) |
| 390 · Тёмная | [![Правила услуги · before](before/policy-dark-390.jpg)](before/policy-dark-390.jpg) | [![Правила услуги · after](after/policy-dark-390.jpg)](after/policy-dark-390.jpg) |

При отсутствии политики убраны ложные нули. При наличии политики редактирование процентов остаётся в настройках возврата.

## Рекламные подключения

`network/advertising/connections?branch={branch}`

| Окно | До | После |
|---|---|---|
| 1440 · Светлая | [![Рекламные подключения · before](before/integrations-light-1440.jpg)](before/integrations-light-1440.jpg) | [![Рекламные подключения · after](after/integrations-light-1440.jpg)](after/integrations-light-1440.jpg) |
| 1440 · Тёмная | [![Рекламные подключения · before](before/integrations-dark-1440.jpg)](before/integrations-dark-1440.jpg) | [![Рекламные подключения · after](after/integrations-dark-1440.jpg)](after/integrations-dark-1440.jpg) |
| 390 · Светлая | [![Рекламные подключения · before](before/integrations-light-390.jpg)](before/integrations-light-390.jpg) | [![Рекламные подключения · after](after/integrations-light-390.jpg)](after/integrations-light-390.jpg) |
| 390 · Тёмная | [![Рекламные подключения · before](before/integrations-dark-390.jpg)](before/integrations-dark-390.jpg) | [![Рекламные подключения · after](after/integrations-dark-390.jpg)](after/integrations-dark-390.jpg) |

Карточки объясняют назначение Метрики и Директа для компании и ведут к конверсиям и источникам. История пуста.

## Ошибка подключения

`network/advertising/connections?branch={branch}`

| Окно | До | После |
|---|---|---|
| 1440 · Светлая | [![Ошибка подключения · before](before/error-light-1440.jpg)](before/error-light-1440.jpg) | [![Ошибка подключения · after](after/error-light-1440.jpg)](after/error-light-1440.jpg) |
| 1440 · Тёмная | [![Ошибка подключения · before](before/error-dark-1440.jpg)](before/error-dark-1440.jpg) | [![Ошибка подключения · after](after/error-dark-1440.jpg)](after/error-dark-1440.jpg) |
| 390 · Светлая | [![Ошибка подключения · before](before/error-light-390.jpg)](before/error-light-390.jpg) | [![Ошибка подключения · after](after/error-light-390.jpg)](after/error-light-390.jpg) |
| 390 · Тёмная | [![Ошибка подключения · before](before/error-dark-390.jpg)](before/error-dark-390.jpg) | [![Ошибка подключения · after](after/error-dark-390.jpg)](after/error-dark-390.jpg) |

В исходной форме отправлены некорректные данные без счётчика и логина. В новой форме это отдельная проверка без сохранения. После исправления ID повтор прошёл. DEMO — синтетическое имя переменной.

## Приёмка

- [Финансы](../../../../test/payments/finance_workplace_test.exs) проверяют двух клиентов с одинаковым именем, выбор сотрудника, отсутствие строки чужой локации, отказ роли, возврат к курсору, сумму сертификата, частичный возврат и повтор из двух вкладок. При неподтверждённом платеже обновление перечитывает данные Ritmica. Число попыток осталось равным единице. В первом тесте счётчик обращался к общей схеме, исправлен на схему тестовой компании.
- [Продвижение](../../../../test/growth/growth_workplace_test.exs) проверяет пустую историю, ошибку и повтор без изменения активной конфигурации, переходы и отсутствие имени переменной в ответе. Ошибка проверки сбрасывала ввод в браузере. Поле теперь сохраняется локально до смены подключения. Проверяется только формат. Нет реальных платежей, запросов к поставщикам и отправок.
- Chrome прошёл на временном сценарии в фикстуре finance sheets из finance_workplace_test.exs с блоком advertising. В фильтрах проверены Enter, стрелка вниз, Escape, Tab и Shift+Tab. Повтор проверки полей выполнен после исправления ID. Горизонтального переполнения документа на двух ширинах не найдено. Для возврата использованы те же четыре исходных кадра операции. Итого 36 исходных кадров и 40 итоговых. После съёмки добавлены подсказка title и связь aria-describedby для имени переменной. Демо восстановлено без пересборки.
- Сохранены защищённая форма визита, меню, ссылки этапа 10, роли, формулы и управление поставщиками платформы. Изменения касаются чтения финансов и проверки полей. Проекции расписания не менялись. Отдельный браузерный обход Master, проверка экстремальной длины имён и полный CI здесь не выполнялись.

### Команды

```sh
export MIX_ENV=test POSTGRES_PORT=55439 POSTGRES_DB=ritmica_test
mix format --check-formatted
mix compile --warnings-as-errors
elixir scripts/test_groups.exs matrix
mix test test/payments/{shared_loyalty,finance_workplace,payments,reports_payroll_workplace}_test.exs test/growth/{growth_workplace,crm}_test.exs test/workplace/{entity_navigation,visual_rules}_test.exs
mix run --no-start --no-compile scripts/boundaries.exs
mix xref graph --format cycles --label compile-connected --fail-above 0
git diff --check
```

Прошли 67 тестов, формат, компиляция, матрица и проверка diff. После регистрации validate_connection/3 в контракте фасада проверены 852 модуля и 11 428 связей, исключений и циклов compile-connected нет. Далее [этап 12](../../../../docs/specs/cabinet-ux-spec.md#s12).
