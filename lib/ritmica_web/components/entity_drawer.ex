defmodule RitmicaWeb.EntityDrawer do
  @moduledoc "Information-first drawer for an already scoped record. Parent controls URL and editing."
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  attr(:title_id, :string, required: true)
  attr(:title, :string, required: true)
  attr(:caption, :string, required: true)
  attr(:panel_back, :any, default: nil)
  attr(:visit_exit, :boolean, default: false)

  def panel_heading(assigns) do
    ~H"""
    <p class={["work-context-caption", @panel_back && "panel-back-caption"]}>
      <.link :if={@panel_back} patch={elem(@panel_back, 0)} replace
        class="schedule-drawer-back panel-back-arrow" data-visit-exit={@visit_exit}
        aria-label={elem(@panel_back, 1)} data-tooltip={elem(@panel_back, 1)}>
        <RitmicaWeb.JournalComponents.journal_icon name="arrow-left" />
      </.link>
      {@caption}
    </p>
    <h2 id={@title_id}>{@title}</h2>
    """
  end

  attr(:panel_back, :any, default: nil)
  attr(:id, :string, required: true)
  attr(:trigger, :string, required: true)
  attr(:fallback_trigger, :string, default: nil)
  attr(:title, :string, required: true)
  attr(:caption, :string, required: true)
  attr(:close, :string, required: true)
  attr(:back, :any, default: nil)
  attr(:focus_when, :string, default: nil)
  attr(:actor, :integer, required: true)
  attr(:token, :string, required: true)
  attr(:org, :map, default: nil)
  attr(:zone, :string, default: nil)
  attr(:target, :any, required: true)
  attr(:tab, :string, default: nil)
  attr(:path, :any, required: true)
  attr(:tabs, :list, default: [])
  slot(:summary)
  slot(:actions)
  slot(:inner_block, required: true)

  def drawer(assigns) do
    tabs = if assigns.tabs == [], do: [{"info", gettext("Информация")}], else: assigns.tabs

    tabs =
      if assigns.target && Ritmica.Permissions.available?(assigns.org, :notes),
        do: List.insert_at(tabs, 1, {"notes", gettext("Заметки")}),
        else: tabs

    active = if List.keymember?(tabs, assigns.tab, 0), do: assigns.tab, else: elem(hd(tabs), 0)
    assigns = assign(assigns, sections: tabs, active: active)

    ~H"""
    <RitmicaWeb.WorkplaceControls.dialog id={@id} phx-hook="GroupSheet" data-return-focus={@trigger} data-return-focus-fallback={@fallback_trigger} data-focus-when={@focus_when}
      class="work-sheet schedule-record-drawer entity-drawer" aria-labelledby={@id <> "-title"}>
      <.link patch={unless @back, do: @close} navigate={if @back, do: elem(@back,0)} replace
        data-group-close class="ritmica-dialog-close" aria-label={gettext("Закрыть")}></.link>
      <RitmicaWeb.DetailPanel.panel id={@id <> "-panel"} label={@caption} current={@active}>
        <:summary>
          <div class="schedule-drawer-summary">
            <.link :if={@back} navigate={elem(@back,0)} replace data-group-close class="schedule-drawer-back">
              <RitmicaWeb.JournalComponents.journal_icon name="arrow-left" />{elem(@back,1)}
            </.link>
            <.panel_heading title_id={@id <> "-title"} title={@title} caption={@caption} panel_back={@panel_back} />
            {render_slot(@summary)}
          </div>
        </:summary>
        <:actions :if={@actions != []}>
          <div class="schedule-drawer-actions">{render_slot(@actions)}</div>
        </:actions>
        <:tab :for={{key,label} <- @sections} key={key} patch={@path.(key)}>{label}</:tab>
        <.live_component :if={@active == "notes"} module={RitmicaWeb.EntityNotes}
          id={"#{@id}-notes-#{elem(@target,0)}-#{elem(@target,1)}"} form_id={"#{elem(@target,0)}-note"}
          actor={@actor} work_token={@token} org={@org} zone={@zone} target={@target} />
        <%= if @active != "notes" do %>
          {render_slot(@inner_block,@active)}
        <% end %>
      </RitmicaWeb.DetailPanel.panel>
    </RitmicaWeb.WorkplaceControls.dialog>
    """
  end

  defdelegate return_path(org, raw, kind), to: RitmicaWeb.EntityTrail, as: :legacy
end
