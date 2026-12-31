defmodule RitmicaWeb.CustomerTable do
  @moduledoc "The company and location directories share a single customer row and table frame."
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.{AdminFields, DataTable}

  attr(:rows, :list, required: true)
  attr(:row_id, :any, required: true)
  attr(:name, :any, required: true)
  attr(:open, :any, required: true)
  attr(:contacts, :boolean, required: true)
  slot(:location, required: true)
  slot(:performer)
  slot(:category)
  slot(:stage)
  slot(:action, required: true)

  def table(assigns) do
    ~H"""
    <SaladUI.Card.card :if={@rows != []} class="work-card ops-table ops-clients">
      <DataTable.table rows={@rows} row_id={@row_id}>
        <:col :let={row} label={gettext("Имя")}>
          <% name = @name.(row) %>
          <% path = @open.(row) %>
          <.link :if={path} patch={path} id={"client-name-#{row.id}"} aria-haspopup="dialog" class="ops-client-link">
            <SaladUI.Avatar.avatar class="ops-avatar" aria-hidden="true">{AdminFields.initials(name)}</SaladUI.Avatar.avatar>
            {name}
          </.link>
          <span :if={!path}>{name}</span>
        </:col>
        <:col :let={row} label={gettext("Локация")}>{render_slot(@location, row)}</:col>
        <:col :if={@performer != []} :let={row} label={gettext("Исполнитель")}>{render_slot(@performer, row)}</:col>
        <:col :if={@category != []} :let={row} label={gettext("Категория")}>{render_slot(@category, row)}</:col>
        <:col :if={@stage != []} :let={row} label={gettext("Статус клиента")}>{render_slot(@stage, row)}</:col>
        <:col :if={@contacts} :let={row} label={gettext("Телефон")} class="customer-phone">{row.phone || "—"}</:col>
        <:col :let={row} label={gettext("Действия")} class="row-actions" align="end" label_visibility={:header}>
          <% path = @open.(row) %>
          <DataTable.action :if={path} id={"client-open-#{row.id}"} icon="eye" aria-haspopup="dialog"
            patch={path} label={gettext("Открыть карточку «%{name}»", name: @name.(row))} />
          {render_slot(@action, row)}
        </:col>
      </DataTable.table>
    </SaladUI.Card.card>
    """
  end
end
