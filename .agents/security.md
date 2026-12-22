# Границы доступа

При ускорении выдачи перепроверь [допуск и область чтения](../docs/specs/schedule-reads-spec.md#journal) на каждом самостоятельном входе. Прогретое расписание не даёт прав на клиентские данные, деньги, снятую форму или чужую локацию.

При смене маршрута, роли или идентификатора проверяй отказ на сервере. Скрытая кнопка не защищает команду.

| Вход и владелец | Отрицательная проверка |
| --- | --- |
| Оператор /admin и кабинет /panel — [WorkplaceAuth](../lib/ritmica_web/workplace_auth.ex) и [Workplace](../lib/ritmica/workplace.ex) | [Смена аккаунта и окончание визита оператора](../test/workplace/workplace_access_test.exs) должны лишать старую вкладку доступа. Не смешивай назначения сессий. |
| «Только свои» — [Access](../lib/ritmica/access.ex) и [Catalog.visible_performers](../lib/ritmica/catalog.ex) через [Scope](../lib/ritmica/scheduling/scope.ex) | [Исполнитель](../test/scheduling/journal_windows_test.exs) не должен менять чужое окно даже по прямому ID. |
| Публичный вход — [ClientLogin.Providers](../lib/ritmica/client_login/providers.ex) | [Токен Telegram](../test/channels/provider_token_test.exs) с чужой аудиторией, истёкшим сроком или неверным nonce должен отклоняться. |

## Фото сотрудника

[StaffPhotoController](../lib/ritmica_web/controllers/staff_photo_controller.ex) проверяет HTTP-сессию кабинета и формат параметров. [Catalog.staff_photo_variant/5](../lib/ritmica/catalog.ex) проверяет доступ к профилю. [Publication.staff_photo/2 и preview_photo/5](../lib/ritmica/publication.ex) проверяют предложение в выбранной публикации или предпросмотре. Только после проверки запрашивай производную у Media. Не передавай каталог из параметров клиента.

- admin требует сессию staff, членство, видимость исполнителя и активный вариант с указанным UUID. Владелец может видеть ещё не назначенный профиль. Сохрани private, no-store и 404 при отказе. [Тест кабинета](../test/catalog/studio_workplace_test.exs#L729) сравнивает запрос без сессии и разрешённый редирект. При изменении добавь подмену компании при совпадающем ID и проверь 404 без ссылки на хранилище.
- public получает каталог опубликованной формы. Разрешена только пара исполнитель и локация в предложении. Проверь [некорректную локацию и недоступного исполнителя](../test/channels/classic_booking_test.exs#L36). Не выдавай административный вариант по публичному URL.

Затем проверь [изоляцию данных](data-and-migrations.md) и [диалог фото](web.md).

В домене используй [Signing](../lib/ritmica/signing.ex) и [BaseURL](../lib/ritmica/base_url.ex). Назначение, состав данных и срок задаёт владелец операции. При изменениях проверь [совместимость старой подписи и смену компании](../test/foundation/organization_storage_test.exs). [Матрица полномочий](../development/modularity/07-report.md) описывает допуск кабинета, публичной формы и фоновых задач.

Для [проверки файлов](../docs/operations/schedule-reads.md#проверка-файлов-компании) запусти на отдельной ritmica_test `MIX_ENV=test mix test development/schedule-reads/files_test.exs --max-cases 1`. Проверяй отказ бакета отдельно от отсутствующего ключа, недоступную схему, историю отката, смену локации и старые задания. Применяй [сроки каждого вида](../development/schedule-reads/14-report.md) отдельно. Не выводить ключи объектов, подписанные URL и содержимое.
