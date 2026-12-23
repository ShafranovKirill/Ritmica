defmodule RitmicaWeb.Loading do
  @moduledoc "Shared loading states and placeholders for workplace and booking screens."
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  @types [:calendar, :table, :cards, :form, :dashboard, :list]

  attr(:type, :atom, values: @types, default: :list)
  attr(:loading, :boolean, default: false)
  attr(:label, :string, default: nil)
  attr(:error, :string, default: nil)
  attr(:class, :string, default: nil)
  attr(:rest, :global)
  slot(:inner_block, required: true)
  slot(:retry)

  def region(assigns) do
    ~H"""
    <div class={["work-loading-content", @class]} aria-busy={if @loading, do: "true", else: "false"} {@rest}>
      <.skeleton :if={@loading} type={@type} label={@label} />
      <div :if={!@loading && @error} class="work-loading-error" role="alert">
        <p>{@error}</p>
        {render_slot(@retry)}
      </div>
      {if !@loading && !@error, do: render_slot(@inner_block)}
    </div>
    """
  end

  attr(:type, :atom, values: @types, default: :list)
  attr(:label, :string, default: nil)
  attr(:visible_label, :boolean, default: false)
  attr(:class, :string, default: nil)

  def skeleton(assigns) do
    ~H"""
    <div class={["work-skeleton", "work-skeleton-#{@type}", @class]} role="status">
      <span class={["work-skeleton-label", !@visible_label && "work-skeleton-sr-only"]} data-skeleton-label>
        {@label || gettext("Загрузка данных")}
      </span>
      <div class="work-skeleton-shapes" aria-hidden="true">
        <%= case @type do %>
          <% :calendar -> %>
            <div class="work-skeleton-calendar-head">
              <span :for={_ <- 1..4} class="work-skeleton-bar"></span>
            </div>
            <div class="work-skeleton-calendar-grid">
              <span :for={_ <- 1..3} class="work-skeleton-bar"></span>
            </div>
          <% :table -> %>
            <div :for={_ <- 1..5} class="work-skeleton-row">
              <span :for={_ <- 1..3} class="work-skeleton-bar"></span>
            </div>
          <% :cards -> %>
            <div :for={_ <- 1..3} class="work-skeleton-card">
              <span class="work-skeleton-bar"></span>
              <span class="work-skeleton-bar"></span>
            </div>
          <% :form -> %>
            <div :for={_ <- 1..3} class="work-skeleton-field">
              <span class="work-skeleton-bar"></span>
              <span class="work-skeleton-bar"></span>
            </div>
          <% :dashboard -> %>
            <div class="work-skeleton-metrics">
              <div :for={_ <- 1..3} class="work-skeleton-card">
                <span class="work-skeleton-bar"></span>
                <span class="work-skeleton-bar"></span>
              </div>
            </div>
            <div class="work-skeleton-chart">
              <span :for={_ <- 1..6} class="work-skeleton-bar"></span>
            </div>
          <% :list -> %>
            <div :for={_ <- 1..4} class="work-skeleton-list-row">
              <span class="work-skeleton-bar"></span>
              <span class="work-skeleton-bar"></span>
            </div>
        <% end %>
      </div>
    </div>
    """
  end

  def navigation(assigns) do
    ~H"""
    <div id="work-navigation-loading" class="work-navigation-loading" role="status" hidden>
      <span class="work-skeleton-sr-only">{gettext("Загрузка данных")}</span>
    </div>
    """
  end
end
