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
            <.rows class="work-skeleton-row" count={5} bars={3} />
          <% :cards -> %>
            <.rows class="work-skeleton-card" count={3} />
          <% :form -> %>
            <.rows class="work-skeleton-field" count={3} />
          <% :dashboard -> %>
            <div class="work-skeleton-metrics">
              <.rows class="work-skeleton-card" count={3} />
            </div>
            <div class="work-skeleton-chart">
              <span :for={_ <- 1..6} class="work-skeleton-bar"></span>
            </div>
          <% :list -> %>
            <.rows class="work-skeleton-list-row" count={4} />
        <% end %>
      </div>
    </div>
    """
  end

  attr(:class, :string, required: true)
  attr(:count, :integer, required: true)
  attr(:bars, :integer, default: 2)

  defp rows(assigns) do
    ~H"""
    <div :for={_ <- 1..@count} class={@class}>
      <span :for={_ <- 1..@bars} class="work-skeleton-bar"></span>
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
