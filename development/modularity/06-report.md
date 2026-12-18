# Афина · 6. Команды кабинета и чтение из веб-слоя

18.12.2026 · Вход `492939b` на `codex/athena-modularity`. [Карточка 6](https://app.notion.com/p/43a31ec95e4481fbb85bdf892d16decc) · [ТЗ](https://app.notion.com/p/43a31ec95e44815fbc7fd4529df7c0ae). Удалённый develop совпал с локальным `50ca414` по ls-remote, rev-list показал 0/10. Fetch прервался на bad object в refs/codex/turn-diffs/checkpoints. Ссылки сохранены.

В Athena `70d6d55` проверены identity/accounts.ex, content/search_index.ex, media/access.ex и media/delivery.ex. Для журнала и очереди сохранены обычные транзакции. Потребителям нужны итоговый ID и причина отказа, промежуточные результаты шагов не нужны.

## Карта вызовов и границы отката

- [x] **6.1.** Раньше NewJournalEntry открывал Repo.transaction и вызывал CustomerPicker, BookingSeries, BookingEditor и BookingReservations. Теперь [Bookings.save_journal_entry/7](../../lib/ritmica/bookings.ex) передаёт команду [SaveJournalEntry](../../lib/ritmica/scheduling/save_journal_entry.ex). Сохранены ревизия, конвертация резерва, ключ основной записи, суффикс `-repeats` и возврат первого ID. WaitlistPanel вызывал создание клиента и Waitlist.add внутри Repo.transaction. Теперь [Waitlist.add_entry/6](../../lib/ritmica/waitlist.ex) вызывает [AddWaitlistEntry](../../lib/ritmica/scheduling/add_waitlist_entry.ex). Оба сценария используют [Customers.with_entry_customer/6](../../lib/ritmica/customers.ex). Новый клиент создаётся с ключом `-customer`, кандидат повторно проходит with_selection под блокировкой, локальный ID проверяет конечная команда. CustomerPicker нормализует ввод и переводит ошибки полей.
- [x] **6.2.** StaffPhotoController выполнял exists? и one, BookingPreviewController читал организацию через get. Теперь [Catalog](../../lib/ritmica/catalog.ex) проверяет видимость сотрудника, [Publication](../../lib/ritmica/publication.ex) выбирает организацию, форму, снимок и пару локация–исполнитель. Предпросмотр проверяет оператора или владельца, токен редактора, версию или ревизию. [Media](../../lib/ritmica/media.ex) проверяет активный UUID, выдаёт URL или декодирует старый клиентский WebP. HTTP-слой сохранил 404 и private, no-store.
- [x] **6.3.** SpaceCalendar, SpaceField и JournalEntryFields передали выбор схемы Scheduling и Spaces. Составные записи профиля, расписания, участия, возврата и чека перешли из обработчиков и Access-колбэков в [SaveStaff](../../lib/ritmica/save_staff.ex), [SessionCommands](../../lib/ritmica/scheduling/session_commands.ex) и [Payments](../../lib/ritmica/payments.ex). Команды редакторов и именованные выборки журнала, окон, групп, отчётов, CRM, каталога, онбординга и публикации доступны через фасады владельцев. Не менялись схемы, маршруты, интерфейс и зависимости.

Для частичного возврата восстановить из `492939b` соответствующий обработчик, его операцию и строки реестра и исключений одной правкой. Общий контракт Customers удалять только после возврата последнего потребителя. Для полного возврата отменить коммит реализации и обновить передачу. Двойной записи и миграций нет.

## Проверка зависимостей

[Политика](../../scripts/boundaries/policy.exs) также запрещает Web открывать контекст записи через Access и Customers или получать производную напрямую через Media. [Негативные пробы](../../test/foundation/boundaries_test.exs) проверяют старые вызовы и разрешённые замены. По исходникам в Web нет Ecto.Query, транзакций, выбора схемы и SQL. У Repo осталось только вычисление revision/1.

510 модулей, 9 154 связи, 1 364 исключения против 506, 9 044 и 1 628. Удалены только 264 связи Web. Полный список с операцией, владельцем назначения по [реестру](../../scripts/boundaries/modules.txt) и прежним этапом можно получить на коммите реализации.

```sh
git diff -U0 492939b HEAD -- scripts/boundaries/exceptions.txt | grep '^-RitmicaWeb'
```

Убраны 13 исключений этапа 6, 34 этапа 5, 9 этапа 7, 35 этапа 8, 147 этапа 9 и 26 этапа 11. В xref остались две компоненты из 330 и 2 файлов вместо 326 и 2. Крупная включает четыре новых модуля, число compile и export осталось 12 и 121.

Остаток Web по [точным парам и операциям](../../scripts/boundaries/exceptions.txt) включает ссылки на типы и модули. Владелец указан во втором столбце через реестр. Сроки пересмотра ниже учитывают старую маркировку публикации.

| Количество | Владелец и назначение | Пересмотр |
| ---: | --- | --- |
| 16 | Core, ссылка на Repo и вычисление ревизии загруженной записи | 7 |
| 55 | Catalog и Organizations, валидация полей, часы, описание и параметры фото | 8 |
| 138 | Visits, Delivery и Money, настройки SMS, тип льготы, календарные расчёты, форма серии, темы событий и доступность действий | 9 |
| 55 | Publication, представление опубликованного каталога, путей и оформления, старая метка 5 | 10 |
| 22 | Reports, Customers, Growth и Operations, справочники, параметры форм, readiness и признаки конфигурации | 11 |

## Проверки

На PostgreSQL 17 в отдельных временных контейнерах применены ecto.create и ecto.migrate для ritmica_test. Первый параллельный запуск с принудительной компиляцией прерван из-за недоступных модулей. Его база сохранила тестовые организации, семь проверок на этой базе упали. Для повторов использованы чистые базы и отдельная папка сборки графа.

- До последнего переноса проверки редактора и условий публикации полный mix test на чистой базе показал 621 тест, 2 исключены по тегу browser, один сбой [assert_patch в профиле оператора](../../test/workplace/operator_business_profile_test.exs#L34). На финальном коде файл с тем же seed 510298 прошёл три раза по 5 тестов. Причину единичного сбоя не установили. Весь набор повторно на финальном SHA не запускался.
- На финальном коде 141 тест в 19 файлах прошёл, включая journal_booking, booking_editor, booking_series, shared_customers, media_processing, studio_workplace, classic_booking, publication_workplace, operator_business_profile и проверки изоляции. Проверены откат клиента, серии и occupancy, повтор и конфликт ключа, отзыв прав, чужая локация, совпадающие ID в двух схемах, 404 без Location и форматы производных. В тестах уборки ожидаемые сообщения о блокировках. ImageMagick 7 предупреждает о команде convert.
- Chrome, `RITMICA_BROWSER=1 mix test test/browser/staff_photo_test.exs`, 1/1, 390 и 1440 px, клавиатура, касание, Escape и возврат фокуса. Дважды до исправления тест измерял рамку сразу после изменения ширины, до обработки ResizeObserver. Добавлено ожидание двух кадров, точность сравнений прежняя. После исправления два успешных запуска. Режим RITMICA_BROWSER_MEDIA с реальным хранилищем не включался.
- Пройдены mix format --check-formatted, MIX_ENV=test mix compile --warnings-as-errors, scripts/boundaries.exs, mix xref graph --format cycles, elixir scripts/test_groups.exs matrix (9 групп), проверка ссылок и git diff --check. Временные контейнеры остановлены. Образ, статика и CI не менялись. Полный CI нужен на этапе 12.

Далее 7.1 — граница хранения организации. Перед изменением зафиксировать образцы токенов и ответов команд на текущей версии.
