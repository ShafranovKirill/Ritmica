# UI-09 · состояния форм и роли

Ниже — отдельно проверенные состояния ExUnit на PostgreSQL 17. Ссылки ведут к сценариям и утверждениям. Браузерные проверки на одноразовых данных перечислены [отдельно](isolated). Область действия строки ограничена указанным сценарием. Полный перечень вариантов видимости, ролей и способов ввода по 1 614 упоминаниям компонентов из него вывести нельзя.

| Раздел и состояние | Результат | Тест в test/foundation |
|---|---|---|
| Вход без сессии, два кабинета | У каждой формы своё действие, GET не отправляет код | [workplace_access](../../../../test/workplace/workplace_access_test.exs#L790) |
| Роль, открытый отчёт | После ограничения доступа прежние данные исчезают | [reports_payroll_workplace](../../../../test/payments/reports_payroll_workplace_test.exs#L93) |
| Свои данные исполнителя | Личная статистика исключает коллегу | [reports_payroll_workplace](../../../../test/payments/reports_payroll_workplace_test.exs#L12) |
| Настройки, незавершённое редактирование | Черновик сброшен при уходе, прямой вход ограничен филиалом | [studio_workplace](../../../../test/catalog/studio_workplace_test.exs#L1473) |
| Услуга, режим приёма платежей | В обоих редакторах виден конфликт с обязательной предоплатой | [studio_workplace](../../../../test/catalog/studio_workplace_test.exs#L257) |
| Услуга, неверный и исправленный ввод | Ошибки и запись остаются у выбранной услуги | [studio_workplace](../../../../test/catalog/studio_workplace_test.exs#L1311) |
| Сотрудник, зависимый филиал | До удаления назначения показаны последствия | [studio_workplace](../../../../test/catalog/studio_workplace_test.exs#L792) |
| Рабочий день, пересечения | Вложенные и повторные интервалы отклонены, расписание сохранено | [studio_workplace](../../../../test/catalog/studio_workplace_test.exs#L936) |
| Массовая запись смен | Сохранены несколько смен, открывается неделя нужного сотрудника | [studio_workplace](../../../../test/catalog/studio_workplace_test.exs#L998) |
| Массовое действие, чужой код | Код привязан к пользователю и конкретному плану | [studio_workplace](../../../../test/catalog/studio_workplace_test.exs#L873) |
| Смена, параллельная запись | Пересчитаны последствия, запрошен новый код | [studio_workplace](../../../../test/catalog/studio_workplace_test.exs#L1573) |
| Массовая отмена групп, конфликт | Прежний предпросмотр отклонён после изменения занятия | [groups_workplace](../../../../test/scheduling/groups_workplace_test.exs#L305) |
| CRM, неверный телефон | Введённое имя сохранено, поле отмечено ошибочным | [operations_workplace](../../../../test/growth/operations_workplace_test.exs#L152) |
| CRM, смена карточки | Ошибка сбрасывается, видны данные нового клиента | [operations_workplace](../../../../test/growth/operations_workplace_test.exs#L162) |
| CRM, сохранение и возврат | Новое имя видно в карточке, фильтр списка восстановлен | [operations_workplace](../../../../test/growth/operations_workplace_test.exs#L166) |
| Импорт, смешанный результат | Повтор той же операции и восстановление результатов строк | [operations_workplace](../../../../test/growth/operations_workplace_test.exs#L313) |
| Окна, потеря доступа или занятый старт | Старое действие не создаёт предпросмотр | [operations_workplace](../../../../test/growth/operations_workplace_test.exs#L405) |
| Лист ожидания, потеря контактов или филиала | Отказ, очередь SMS пуста | [operations_workplace](../../../../test/growth/operations_workplace_test.exs#L543) |
| CRM, возврат из визита | Сохранены сегмент и этап воронки | [growth_workplace](../../../../test/growth/growth_workplace_test.exs#L30) |
| Абонемент, условия покупки услуги | Проверены требование абонемента и расход посещения | [conditional_booking](../../../../test/channels/conditional_booking_test.exs#L240) |
| Абонемент и отмена | Групповое посещение покрыто, отмена не расходует посещение | [business_setup](../../../../test/catalog/business_setup_test.exs#L121) |
| Сертификат, продажа и подарок | По два submit, два сертификата и одна операция на 150 000 копеек | [finance_workplace](../../../../test/payments/finance_workplace_test.exs#L196) |
| Оплата и возврат | Льготы, остаток, чек и повтор возврата | [finance_workplace](../../../../test/payments/finance_workplace_test.exs#L229) |
| Финансовые реестры, обратный диапазон дат | Ошибочные даты доступны для исправления при повторном входе | [finance_workplace](../../../../test/payments/finance_workplace_test.exs#L526) |
| Подключение, оператор | Незаконченный шаг читается повторно, устаревшая версия отклонена | [admin_deployment](../../../../test/foundation/admin_deployment_test.exs#L8) |
| Редактор, владелец и администратор филиала | Во второй вкладке обнаружена устаревшая форма, ссылки ограничены | [publication_workplace](../../../../test/channels/publication_workplace_test.exs#L332) |
