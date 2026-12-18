# Этап 1 · Инструкции для агентов

База Ritmica `50ca414`, образец Athena `70d6d55` только для чтения. [Запуск](https://app.notion.com/p/43a31ec95e448133b790e012316e4f20) · [ТЗ](https://app.notion.com/p/43a31ec95e44815fbc7fd4529df7c0ae) · [Карточки](https://app.notion.com/p/43a31ec95e4481fbb85bdf892d16decc).

- [x] 1.1. [AGENTS.md](../../AGENTS.md) сохраняет ограничения, старые очереди и ведёт в [индекс](../../.agents/00-index.md).
- [x] 1.2. Семь инструкций указывают владельцев, ограничения, примеры и проверки. Проверки будущих этапов отмечены как план.
- [x] 1.3. Маршруты пройдены по дереву. Отдельных файлов инструкций других агентов в Git нет. Общий вход остаётся единственным.

## Приёмка маршрутов

Каждый пример начинается с AGENTS.md и индекса. Последняя колонка указывает найденную проверку для будущего изменения кода.

| Запрос | Цепочка и результат | Проверка |
| --- | --- | --- |
| Повторная публикация | [architecture](../../.agents/architecture.md) → [domain](../../.agents/domain.md) → [testing](../../.agents/testing.md). SiteReview вызывает mark_ready перед Publication.publish/6. Поиск ключа в publish предшествует expected_release. | `mix test test/channels/public_booking_forms_test.exs:14` сравнивает весь прежний результат после смены адреса. |
| Доступ к фото | [security](../../.agents/security.md) → [data-and-migrations](../../.agents/data-and-migrations.md) → [web](../../.agents/web.md). StaffPhotoController проверяет сессию и видимость в кабинете, предложение формы в публичном каталоге. | [Кабинет](../../test/catalog/studio_workplace_test.exs#L729), [публичный 404](../../test/channels/classic_booking_test.exs#L36), `RITMICA_BROWSER=1 mix test test/browser/staff_photo_test.exs`. Подмену компании при равных ID проверить отдельно при изменении доступа. |
| Редактор описания | [web](../../.agents/web.md) → [environment](../../.agents/environment.md) → [testing](../../.agents/testing.md). RichDescription и StaffDescription из assets/workplace/staff-description.js, результат в priv/static/vendor/staff-description.js. | `npm --prefix assets/workplace run build:description`, [тест поля](../../test/catalog/editor_fields_test.exs#L26), в браузере сохранить и открыть снова на двух ширинах. |

«Этап 1 архитектуры» ведёт в [старую очередь](../architecture/README.md) → [Запросы и блокировки](../architecture/01-performance.md). «Этап 1 модульности» ведёт в раздел 1 [очереди Афины](https://app.notion.com/p/43a31ec95e4481fbb85bdf892d16decc) → инструкции. В Git исходных карточек модульности пока нет, требуется доступ к Notion.

## Ревью и откат

Сверены три страницы Notion, источники и строки тестов, пути сборки, относительные ссылки и порядок документов. Прежний текст корневых правил после заголовка сохранён полностью. Проверка изменений — `git diff --cached --check`. Изменена только документация. ExUnit, браузер, Docker и пересборка статики не запускались. При ошибке маршрута восстановить прежнюю ссылку до исправления индекса. Для полного отката отменить коммиты этапа в обратном порядке.

Далее 2.1 — исходный граф владельцев и зависимостей.
