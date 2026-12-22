# Экран и клиентский код

В выборе времени по услуге используй [общий дневной запрос](../docs/specs/schedule-reads-spec.md#contracts). В журнале отдельно проверяй полное открытие, дату, прямую карточку и обновления вкладки. Не загружай данные по запросу на каждую строку.

Для LiveView, HEEx и JS сохраняй параметры экрана и состояние формы в LiveView или компоненте. Команды и права принадлежат домену. Используй [общие компоненты и правила выбора](../AGENTS.md), [формы](../docs/rules/visual/forms.md), [кнопки](../docs/rules/visual/buttons.md), [цвета](../docs/rules/visual/colors.md) и [сортировку](../docs/rules/visual/ordering.md). Не создавай локальные копии контролов.

[RichDescription](../lib/ritmica_web/components/rich_description.ex) задаёт поле формы. Хук StaffDescription в [исходнике редактора](../assets/workplace/staff-description.js) монтирует редактор, передаёт изменения через скрытое поле и событие input, освобождает наблюдатель и React при уничтожении. Сохрани имя поля и доступную подпись. После [сборки](environment.md) проверь [поле](../test/catalog/editor_fields_test.exs#L26), затем в браузере введи текст, сохрани и повторно открой карточку.

Для фото пройди [сценарий обрезки](../test/browser/staff_photo_test.exs) командой `RITMICA_BROWSER=1 mix test test/browser/staff_photo_test.exs`. Он проверяет клавиатуру и фокус. Доступ к файлу проверяется [отдельно](security.md).

На узкой и широкой ширине проверь Tab, видимый фокус, выбор, ошибку и возврат фокуса после закрытия диалога.
