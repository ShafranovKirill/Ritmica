# 11. Защитная проверка доступа и данных

14.12.2026, Москва (UTC+3). docs/harnexus-audit, ebbcdf7. После fetch расхождение с origin/develop 0/0. Локально изменены development/HANDOFF.md, README.md, development/README.md, вне индекса development/client-research/ и development/harnexus-audit/. Код приложения не менялся. Единственное демо на 4000 до и после тестов ответило ready. Версию процесса по Git не устанавливал.

Из 16 строк этапа 14 сверены в указанном ниже объёме, две ручные проверки заблокированы (A01b и A03b). Этап частично выполнен. Новых подтверждённых нарушений доступа нет. Это выборочная проверка действующих правил и штатных тестов. Активного сканирования, внешней доставки, миграций и изменений демо не было.

## Границы доверия

- [ТЗ, роли и контекст](../../docs/specs/backend-spec.md#L30) и [категории данных](../../docs/specs/backend-spec.md#L19). Служебные контакты и магазины относятся к оператору. Карточка клиента, контакты, согласия, история, заметки и визиты принадлежат организации. Сводки, деньги и файлы требуют отдельных прав. Опубликованный каталог и интервалы доступны в пределах формы.
- A01, A02, A05, D05. [Router](../../lib/ritmica_web/router.ex#L14) разделяет кабинеты, проверяет CSRF. [WorkplaceAuth](../../lib/ritmica_web/workplace_auth.ex#L8) определяет участника по сессии нужного назначения, подписывается на отзыв и учитывает срок. [Оператор](../../test/workplace/operator_business_profile_test.exs#L12) ведёт карточки и контрагентов. [Разделение полномочий](../../test/foundation/organizations_test.exs#L71) и [проверка интеграций](../../test/foundation/platform_integrations_test.exs#L106) не дают владельцу платформенных прав. Временный вход оператора действует как [владелец](../../lib/ritmica/access.ex#L100) одной организации, с исходным автором аудита. [Тест](../../test/workplace/workplace_access_test.exs#L63) проверяет отказ для второй организации и завершение при возврате или отзыве родительского входа.
- [Access](../../lib/ritmica/access.ex#L58) берёт действующее членство для пары аккаунт–организация и текущую политику. [Филиалы](../../lib/ritmica/access.ex#L113) ограничены выдачей, для исполнителя ещё и назначением. [Права](../../lib/ritmica/permissions.ex#L201) учитывают профиль и область own. Одинаковый локальный ID в разных схемах не определяет организацию. Это проверено на [публичной записи, доставке, журнале и экспорте](../../test/foundation/organization_storage_test.exs#L135).
- P03. [Поддомен и API выделенного сайта](../../lib/ritmica_web/router.ex#L164) используют контекст публикации. Проверены [границы формы](../../test/channels/channels_test.exs#L101), [филиал](../../test/channels/classic_booking_test.exs#L177), [гостевая запись и согласие](../../test/channels/channels_test.exs#L363), [подтверждение почты](../../test/channels/email_challenges_test.exs#L53) и [абонемент](../../test/channels/conditional_booking_test.exs#L219). По ТЗ одного совпадения контакта недостаточно для доступа к истории, отмене или переносу. Все варианты подтверждения заново не проходились.

## Матрица T10

В каждой ячейке сначала чтение, затем изменение. «+» разрешено, «−» отказ, «свои» только связанные объекты, «право» зависит от политики. Т — есть прямое утверждение штатного теста на представительный сценарий, К — сверено по коду без отдельного прогона этой комбинации. Буква относится к соседнему решению. Источники строк и столбцов ниже применяются вместе. Для отчётов взят расчётный срез Reports.branch, у него нет ручной записи (н/п). Импорт, выгрузка и настройки вынесены отдельно. Для настроек взяты чтение филиала и изменение его профиля.

| Роль и область | Клиенты | Визиты | Отчёт | Настройки |
|---|---|---|---|---|
| Владелец A, все филиалы A | +Т / +Т | +Т / +Т | +Т / н/п | +Т / +К |
| Администратор B, выданный B1 | право Т / право Т | право Т / право Т | право Т / н/п | +Т / право Т |
| Администратор B, закрытый B2 | −Т / −К | −Т / −К | −Т / н/п | −Т / −Т |
| Ресепшен B1, исходный профиль | +К / +К | +К / +Т | −К / н/п | +К / −К |
| Настраиваемая роль B1, область филиалов | право К / право К | право К / право Т | право К / н/п | +К / право К |
| Исполнитель или профиль own в назначенном B1 | свои Т / −К | свои Т / свои Т | −К / н/п | +К / −К |
| Та же роль, чужой объект B1 | −Т / −К | −Т / −Т | −К / н/п | н/п / н/п |
| Ресепшен, настраиваемая роль или исполнитель вне назначения B2 | −К / −К | −К / −К | −К / н/п | −К / −К |
| Любая рабочая роль в другой организации без членства | −К / −К | −Т / −К | −К / н/п | −Т / −К |
| Оператор без входа в бизнес, без членства, A или B, рабочие маршруты | −К / −К | −К / −К | −К / н/п | −К / −К |
| Оператор внутри A, все филиалы | +К / +К | +К / +К | +К / н/п | +Т / +К |
| Оператор внутри A по этой сессии в B | −К / −К | −К / −К | −К / н/п | −Т / −К |
| Гость или клиент, любой рабочий кабинет и филиал | −К / −К | −К / −К | −К / н/п | −К / −К |

- [Две организации](../../test/foundation/organizations_test.exs#L412) — один аккаунт владелец A и администратор B1, B2 скрыт. Отзыв B закрывает B1, сохраняет A. Владелец не имеет закрытого филиала внутри своей организации. Для роли с другим членством матрица применяется заново. [Профили](../../test/foundation/organizations_test.exs#L96), [ресепшен](../../test/foundation/organizations_test.exs#L213), [изменение роли и филиалов](../../test/foundation/organizations_test.exs#L256), [пересечение назначений](../../test/catalog/studio_workplace_test.exs#L483). Для профиля own учитываются также ограничения исходной политики.
- D01. [Customers](../../lib/ritmica/customers.ex#L11) разделяет чтение, создание и редактирование карточки. Изменение заметок отдельно. [Контакты](../../test/growth/operations_workplace_test.exs#L22) и [сетевой поиск](../../test/workplace/network_records_test.exs#L154) зависят от полномочий. [Журнал, история и заметки](../../test/scheduling/bookings_test.exs#L448) проверяют чужую организацию, второй филиал, отсутствие телефона, чужую запись и отказ отмены. [Профиль own](../../test/scheduling/bookings_test.exs#L520) ограничивает перенос. [Действия по визиту](../../test/scheduling/journal_live_test.exs#L1014) не означают права возврата денег.
- [Филиал и сеть](../../lib/ritmica/reports.ex#L9) требуют включённого блока и соответственно reports или manage. [Проверены](../../test/growth/reports_exchange_test.exs#L7) одинаковый результат для владельца и администратора B1, отказ B2 и отказ сетевого отчёта администратору. Личная статистика сюда не входит. [Чтение филиала](../../lib/ritmica/organizations.ex#L313) требует членства, [изменение](../../lib/ritmica/organizations.ex#L378) — edit_branch, создание — manage. Платформенное создание филиала отдельно от рабочих маршрутов.
- В общей строке другой организации Т означает один пример для указанной границы. Не каждую роль прогоняли с каждым объектом. Источник запрета для гостей — [вход](../../lib/ritmica_web/workplace_auth.ex#L8) и [перенаправление гостя](../../test/workplace/workplace_access_test.exs#L465). Публичная запись не открывает рабочий кабинет.

## Сессии и операции

A01, A03. [Код, выход и восстановление](../../test/workplace/workplace_access_test.exs#L172), [приглашение](../../test/foundation/organizations_test.exs#L470), [повторное открытие](../../test/workplace/workplace_access_test.exs#L758), [отзыв в открытой карточке](../../test/workplace/workplace_access_test.exs#L465) и [запрет сохранения смены](../../test/shifts/work_schedule_test.exs#L30) прошли. A03b остаётся без активной демоссылки по [02](stage-02.md). A01b — оба GET register ведут в [recover](../../lib/ritmica_web/controllers/workplace_controller.ex#L27), [форма](../../lib/ritmica_web/components/workplace_layout.ex#L212) отправляет почту в password своего кабинета. Код привязан к назначению и браузеру. Прямых тестов обоих GET не найдено. Два тайм-аута IAB, отправки не было.

[Прямой вход из 05](stage-05.md#L50) дал доступ управляющему и отказ исполнителю во всех трёх разделах. [Серверная загрузка](../../lib/ritmica_web/live/operations/operations_live.ex#L220) выбирает организацию, разрешённый раздел и доступный филиал.

| Раздел | Проверка действия и результат |
|---|---|
| D09 | [Waitlist](../../lib/ritmica/waitlist.ex#L537) проверяет waitlist, филиал и отдельно контакты перед отправкой. [Тест](../../test/growth/operations_workplace_test.exs#L459) повторно проверяет слот и доставку. |
| D10 | [SlotPost](../../lib/ritmica/slot_post.ex#L18) также требует waitlist и проверяет филиал. [Предпросмотр](../../test/growth/operations_workplace_test.exs#L405) отклоняет занятый старт. HN-05-03 относится к форме. |
| D11 | [Политика](../../lib/ritmica/data_exchange/policy.ex#L14) требует exchange и для клиентов доступ к контактам. [Тест](../../test/growth/operations_workplace_test.exs#L381) закрывает B2, экспорт клиентов без контактов и чужой файл. |

Для 12 остаётся прямое отрицательное утверждение по D09/D10 после изменения роли при уже открытом диалоге. Проверить отказ и отсутствие нового приглашения или публикации, отдельно от видимости кнопок.

## Персональные данные и фон

- [Фильтр Phoenix](../../config/config.exs#L39) включает контакты, имена, комментарии, коды и токены. [Repo](../../config/runtime.exs#L93) отключает SQL-лог в показанной ветке конфигурации. [Бизнес-аудит](../../lib/ritmica/audit.ex#L107) требует manage. [Тест удаления](../../test/foundation/business_audit_test.exs#L79) исключает токены подписки. Это не проверка содержимого всех логов, произвольного текста и внешнего прокси.
- T04. [Почтовая нагрузка](../../lib/ritmica/mail.ex#L12) скрыта при инспекции, [очистка и повтор квитанции](../../test/channels/email_challenges_test.exs#L155), [отзыв согласия](../../test/growth/crm_test.exs#L19), [отдельное право управления](../../test/channels/channels_test.exs#L707) и доставка при совпадении локальных ID проверены.
- T05. [Webhook и статус](../../lib/ritmica_web/router.ex#L168) с отключённым логированием маршрутов. [Штатный тест](../../test/payments/payments_test.exs#L280) проверяет магазин, сумму и выключение блока. Повтор и поздняя оплата описаны в [08](stage-08.md). Реального провайдера не вызывали.
- T06. [Выдача XLSX](../../lib/ritmica/data_exchange.ex#L78) повторно проверяет автора, организацию, вид, филиал и регистрирует скачивание. Визиты содержат ID, время, статус и цену. [Повтор импорта и запрет после отзыва](../../test/growth/reports_exchange_test.exs#L112), [календарь](../../test/channels/channels_test.exs#L399) и [раздельные ночные срезы](../../test/growth/report_cards_test.exs#L451) прошли.

## Воспроизведение

HarNexus — catalog info и catalog read для codex-security/threat-model, elixir-phoenix-skills/phoenix-authentication и phoenix-authorization-patterns, trail-of-bits/audit-context-building. Модель границ составлена здесь по ТЗ. Отдельная команда audit-context и специализированный агент Trail of Bits в этой сессии недоступны, вместо их запуска вручную сверены вызовы, условия и тесты. Индекс Ritmica обновлён.

Проверены /tmp/hn-env.sh, PostgreSQL 17 ritmica-hn-test, 127.0.0.1:32769, ritmica_test, версия схемы 20261211001000. Четыре запуска по порядку дали 49, 8, 6 и 4 теста, всего 67 без падений. Seed 534403, 426989, 310362, 670175.

```bash
source /tmp/hn-env.sh && mix test --max-cases 1 test/foundation/{workplace_access,operations_workplace}_test.exs test/foundation/organizations_test.exs:412:470 test/foundation/organization_storage_test.exs:390 test/catalog/studio_workplace_test.exs:387:483 test/workplace/network_records_test.exs:154 test/shifts/work_schedule_test.exs:30 test/scheduling/journal_live_test.exs:258:1014 test/scheduling/bookings_test.exs:448:520 test/growth/reports_exchange_test.exs:7:112 test/growth/report_cards_test.exs:451 test/growth/crm_test.exs:19 test/channels/channels_test.exs:101 test/channels/classic_booking_test.exs:177 test/channels/email_challenges_test.exs:53:155 test/payments/payments_test.exs:280
source /tmp/hn-env.sh && mix test --max-cases 1 test/foundation/business_audit_test.exs:79 test/foundation/organization_storage_test.exs:135:179:309 test/channels/channels_test.exs:363:399:628:707
source /tmp/hn-env.sh && mix test --max-cases 1 test/foundation/organizations_test.exs:71:96:213:256:391 test/foundation/platform_integrations_test.exs:106
source /tmp/hn-env.sh && mix test --max-cases 1 test/workplace/operator_business_profile_test.exs test/channels/conditional_booking_test.exs:219
```

## Передача 12

Сначала сверить development/archive/reviews/test-coverage-review.md, docs/engineering/ci.md и реестр приоритетов с фактическими тестами. Проверить наличие диапазона изменений, затем независимо перепроверить P0/P1 и типовые замечания. По 11 учесть A01b, A03b, D09/D10 и ячейки К. Идея для 13 — в редакторе роли показывать перед сохранением итоговую область, доступ к контактам и выгрузке с учётом филиалов. Критерий — владелец без пробного входа правильно предсказывает доступ к B2 и XLSX после изменения роли. Передать также HN-07-01, HN-08-01, HN-10-01, две быстрые смены даты с сохранением фокуса и доступностью только последнего набора времени из 09, индикацию поиска из 10 и искусственный ответ 422 из 06.
