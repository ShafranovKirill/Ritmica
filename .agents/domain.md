# Команды и повторы

Для команды, меняющей расписание, доступность или отображение визита, проверь [матрицу зависимостей](../docs/specs/schedule-reads-spec.md#invalidation). Учти прежнее и новое положение, повтор, откат, фоновые пути и смену зоны.

Перед изменением записи найди внешнюю транзакцию, ключ или ревизию, журнал и эффект повтора. Не переноси проверку доступа за возврат сохранённого результата. Сбой не должен оставлять частичных изменений.

| Операция и владелец | Что сохранить | Проверка |
| --- | --- | --- |
| [Publication.publish/6](../lib/ritmica/publication.ex) | После допуска, проверки доступности и поиска формы ищи версию по форме, автору и ключу до expected_release. Та же ревизия возвращает прежние ID и release_url, другая даёт idempotency_conflict. Только новый ключ ведёт к сверке ожидаемой публикации и активации с publication.activated. Предшествующий mark_ready в транзакции PublishReviewed пишет publication.ready даже при успешном повторе. При отказе выпуска готовность и аудит откатываются. | [Смена основного адреса](../test/channels/public_booking_forms_test.exs#L14) |
| [Bookings.book](../lib/ritmica/bookings.ex) | Внутри Access.run_locked и [Command.run](../lib/ritmica/command.ex) повтор успешной записи не занимает второе место. Сверь события визита. | [Гонка за место](../test/scheduling/concurrency_test.exs) |
| [Groups.change_session](../lib/ritmica/scheduling/groups.ex) | В change_session_access после блокировки занятия и записей сверяй ревизию. Устаревшее редактирование не должно повторно менять дату или писать аудит. | [Изменение занятия](../test/scheduling/groups_workplace_test.exs) |
| [Passes.issue и apply_to_booking](../lib/ritmica/passes.ex) | Выдача под Payments.managed, применение под Access.run_in_block. Сохраняй ключ команды и записи PassEntry. Повтор не выдаёт второй абонемент и не списывает визит дважды. | [Резерв и восстановление](../test/payments/payments_test.exs#L1092) |
| [Payments.charge](../lib/ritmica/payments.ex) | Transaction.managed охватывает Command.run. VisitFacts.lock_for_payment блокирует доступные визиты по ID и возвращает исходный порядок. При повторе сверяй попытку и суммы, при ошибке подтверждения проверь откат удержаний. | [Платёж](../test/payments/payments_test.exs#L492) |
| [ShiftCancellations.confirm](../lib/ritmica/shift_cancellations.ex) | Payments.managed проверяет автора и digest. Только preview запускает выполнение. Сверь события отменённых записей и class_session.cancelled в ShiftCancellations.Item. Прямой cancel_session не заменяет подтверждение. | [Устаревший план](../test/scheduling/groups_workplace_test.exs#L635) |

Запускай соответствующий файл по [правилам тестирования](testing.md). Для изменения повтора отдельно проверь конфликт входных данных и число записей в журнале.
