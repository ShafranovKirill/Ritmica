defmodule Ritmica.Browser.UIIntegrityTest do
  use ExUnit.Case, async: false
  use Phoenix.Component
  alias RitmicaWeb.{AdminFields, FinanceFields, WorkplaceControls}

  @moduletag :browser

  defp examples(assigns) do
    ~H"""
    <main id="workplace">
      <AdminFields.field name="name" label="Название" />
      <AdminFields.field name="query" label="Поиск" type="search" />
      <form id="unit-fixture" class="work-main admin-main admin-stack">
        <AdminFields.field name="amount" label="Цена" unit="₽" value="1250,50" inputmode="decimal" />
        <AdminFields.field name="duration" label="Продолжительность индивидуального занятия с инструктором" unit="мин" type="number" value="15" />
        <AdminFields.field name="capacity" label="Количество" unit="шт." type="number" value="0" error="Укажите количество" />
      </form>
      <AdminFields.field name="notes" label="Описание" type="textarea" />
      <AdminFields.field name="location" label="Локация" type="select" options={[{"Центр", "1"}]} />
      <WorkplaceControls.input readonly id="link" value="https://example.test/" />
      <WorkplaceControls.input disabled id="disabled" />
      <AdminFields.field name="invalid" label="Имя" error="Введите имя" />
      <AdminFields.field name="missing" label="Услуга" type="select" error="Выберите услугу" />
      <FinanceFields.checkout_link checkout={%{checkout_url: "https://example.test/pay", payment_reference: "fixture"}} show_status={false} />
      <RitmicaWeb.WorkplaceControls.button variant="primary">Сохранить</RitmicaWeb.WorkplaceControls.button>
      <div class="work-filter-row-compact">
        <AdminFields.field name="filter" label="Поиск" type="search" />
        <AdminFields.field name="sort" label="Порядок" type="select" options={[{"По имени", "name"}]} />
        <RitmicaWeb.WorkplaceControls.button variant="outline">Фильтры</RitmicaWeb.WorkplaceControls.button>
      </div>
      <div class="schedule-entry-switch">
        <WorkplaceControls.checkbox name="immediate" role="switch" value="true" />
      </div>
      <div class="service-toggle">
        <WorkplaceControls.checkbox name="visible" role="switch" />
      </div>
      <div class="publication-toggle">
        <WorkplaceControls.checkbox name="locked" role="switch" disabled />
      </div>
      <div class="schedule-editor-grid">
        <AdminFields.field name="compact" label="Поиск" type="search" />
        <AdminFields.field name="room" label="Зал" type="select" options={[{"Зал", "1"}]} />
        <RitmicaWeb.WorkplaceControls.button variant="outline">Выбрать</RitmicaWeb.WorkplaceControls.button>
      </div>
      <form id="photo" data-choose="Выбрать фото" data-drop="Фото" data-invalid="Ошибка формата">
        <input type="hidden" name="photo" />
        <div data-surface></div>
      </form>
      <RitmicaWeb.RichDescription.editor id="description" name="description" label="Описание" />
      <section id="work-journal"></section>
      <WorkplaceControls.dialog id="visit-sheet" class="work-sheet saved-visit-dialog schedule-record-drawer">
        Запись
      </WorkplaceControls.dialog>
      <WorkplaceControls.editor_dialog
        :for={{id, class} <- [{"new-booking-sheet", "appointment-dialog"},
          {"group-schedule-dialog", "schedule-editor-modal"}, {"work-schedule-entry", "schedule-session-editor"}]}
        id={id} class={class} title="Редактор" close_path="/"
      >
        Содержание
      </WorkplaceControls.editor_dialog>
      <WorkplaceControls.dialog id="staff-schedule-dialog" class="work-card journal-sale-dialog staff-schedule-dialog">
        График работы
      </WorkplaceControls.dialog>
      <RitmicaWeb.SectionTabs.sections :for={id <- ["first", "second"]} id={id} label={id}>
        <:panel id={id <> "-a"} label="A">A</:panel>
        <:panel id={id <> "-b"} label="B">B</:panel>
      </RitmicaWeb.SectionTabs.sections>
      <WorkplaceControls.leave_dialog id="notify-rule-leave" title_id="notify-rule-leave-title" title="Сохранить изменения правила?" />
      <RitmicaWeb.FilterBar.empty reset="/panel?branch=7">Ничего не найдено</RitmicaWeb.FilterBar.empty>
      <WorkplaceControls.alert kind="error">Ошибка сохранения</WorkplaceControls.alert>
      <form id="action-fixture">
        <AdminFields.field id="readonly-url" readonly label="Адрес" value="https://example.test/" />
        <span id="time-hint">Местное время</span>
        <AdminFields.field id="action-time" name="entry[time]" type="time" label="Начало" value="09:30"
          hint_id="time-hint" error="Время занято" required />
        <WorkplaceControls.radio name="mode" value="one" checked>Один</WorkplaceControls.radio>
        <WorkplaceControls.radio name="mode" value="two">Два</WorkplaceControls.radio>
        <WorkplaceControls.button id="cancel-action" type="button" variant="outline">Назад</WorkplaceControls.button>
        <WorkplaceControls.button id="icon-action" type="button" variant="icon" aria-label="Добавить">+</WorkplaceControls.button>
        <AdminFields.save_bar danger label="Удалить" />
      </form>
    </main>
    """
  end

  test "control geometry and states in both themes and densities" do
    html = examples(%{}) |> Phoenix.HTML.Safe.to_iodata() |> IO.iodata_to_binary()

    {log, exit} =
      System.cmd("node", ["test/browser/ui_integrity.mjs"],
        env: [{"UI_FIXTURE", html}],
        stderr_to_stdout: true
      )

    assert exit == 0, log
  end
end
