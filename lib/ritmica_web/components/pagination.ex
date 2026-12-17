defmodule RitmicaWeb.Pagination do
  @moduledoc """
  Numbered LiveView navigation. Collections know their size. Cursor feeds know
  only visited boundaries and the next one, never a synthetic total.
  """
  use Phoenix.LiveComponent

  import SaladUI.Pagination,
    only: [pagination_content: 1, pagination_item: 1, pagination_ellipsis: 1]

  use Gettext, backend: Ritmica.Gettext

  def numbers(_, total) when total <= 7, do: Enum.to_list(1..total)

  def numbers(current, total) do
    [1, current - 1, current, current + 1, total]
    |> Enum.filter(&(&1 in 1..total))
    |> Enum.uniq()
    |> Enum.chunk_every(2, 1)
    |> Enum.flat_map(fn
      [n, next] when next > n + 1 -> [n, :gap]
      [n | _] -> [n]
    end)
  end

  attr(:id, :string, required: true)
  attr(:page, :integer, required: true)
  attr(:pages, :integer, required: true)
  attr(:path, :any, default: nil)
  attr(:target, :any, default: nil)
  attr(:more, :boolean, default: false)
  attr(:show_single, :boolean, default: false)

  def pages(assigns) do
    ~H"""
    <.navigation :if={@pages > 1 || @show_single} id={@id}>
      <.pagination_item :if={@page > 1} class="table-page-direction">
        <.step id={@id <> "-prev"} n={@page - 1} path={@path} target={@target} label={gettext("Назад")} />
      </.pagination_item>
      <.pagination_item :if={@pages == 1}>
        {gettext("Страница %{page} из %{pages}", page: 1, pages: 1)}
      </.pagination_item>
      <%= if @pages > 1 do %>
        <.pagination_item :for={n <- numbers(@page, @pages)}>
          <.pagination_ellipsis :if={n == :gap} class="table-page-gap" aria-hidden="true" />
          <span :if={n == @page} class="table-page-number" aria-current="page" aria-label={gettext("Страница %{n}", n: n)}>{n}</span>
          <.step :if={n != :gap && n != @page} id={@id <> "-page-#{n}"} n={n} path={@path} target={@target} label={to_string(n)} number />
        </.pagination_item>
        <.pagination_item :if={@more}>
          <.pagination_ellipsis class="table-page-gap" aria-hidden="true" />
        </.pagination_item>
      <% end %>
      <.pagination_item :if={@page < @pages} class="table-page-direction">
        <.step id={@id <> "-next"} n={@page + 1} path={@path} target={@target} label={gettext("Далее")} />
      </.pagination_item>
    </.navigation>
    """
  end

  # SaladUI 0.14.9 hardcodes an invalid role on its nav and English direction labels.
  defp navigation(assigns) do
    ~H"""
    <nav id={@id <> "-pagination"} class="table-pagination" aria-label={gettext("Страницы результатов")}>
      <.pagination_content class="table-page-list">
        {render_slot(@inner_block)}
      </.pagination_content>
    </nav>
    """
  end

  attr(:id, :string, required: true)
  attr(:previous, :string, required: true)
  attr(:next, :string, required: true)
  attr(:previous_label, :string, required: true)
  attr(:next_label, :string, required: true)

  def links(assigns) do
    ~H"""
    <.navigation :if={@previous || @next} id={@id}>
      <.pagination_item :if={@previous}>
        <.link patch={@previous} class="work-button work-outline">{@previous_label}</.link>
      </.pagination_item>
      <.pagination_item :if={@next}>
        <.link patch={@next} class="work-button work-outline">{@next_label}</.link>
      </.pagination_item>
    </.navigation>
    """
  end

  defp step(assigns) do
    number = assigns[:number]

    assigns =
      assign(assigns,
        class:
          if(number,
            do: "work-button work-outline table-page-number",
            else: "work-button work-outline"
          ),
        aria: if(number, do: gettext("Страница %{n}", n: assigns.n))
      )

    ~H"""
    <.link :if={@path} id={@id} patch={@path.(@n)} class={@class} aria-label={@aria}>{@label}</.link>
    <SaladUI.Button.button :if={@target} id={@id} type="button" variant="outline" class={@class}
      aria-label={@aria} phx-click="page" phx-value-page={@n} phx-target={@target}>{@label}</SaladUI.Button.button>
    """
  end

  # Store only opaque cursor values, never the rows. Changing any filter or
  # scope changes the first URL and discards the previous boundaries.
  @impl true
  def update(%{hidden: true} = assigns, socket) do
    {:ok, assign(socket, id: assigns.id, hidden: true)}
  end

  def update(assigns, socket) do
    current = normalize(assigns.current)
    next = normalize(assigns.next)

    same_scope = socket.assigns[:first] == assigns.first
    known = if same_scope, do: socket.assigns.known, else: %{1 => %{}}

    page = Enum.find_value(known, fn {n, cursor} -> if cursor == current, do: n end)

    {known, more} =
      cond do
        is_nil(page) -> {known, false}
        is_nil(next) -> {truncate(known, page), false}
        known[page + 1] == next -> {known, socket.assigns.more}
        true -> {Map.put(truncate(known, page), page + 1, next), true}
      end

    {:ok,
     socket
     |> assign(assigns)
     |> assign(known: known, page: page, next: next, more: more, hidden: false)}
  end

  defp truncate(known, page) when map_size(known) <= page, do: known
  defp truncate(known, page), do: Map.filter(known, fn {n, _} -> n <= page end)

  defp normalize(nil), do: nil
  defp normalize(map), do: Map.new(map, fn {k, v} -> {k, to_string(v)} end)

  defp url(first, cursor) when map_size(cursor) == 0, do: first

  defp url(first, cursor) do
    uri = URI.parse(first)
    query = (uri.query || "") |> URI.decode_query() |> Map.merge(cursor) |> URI.encode_query()
    URI.to_string(%{uri | query: query})
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="cursor-pagination">
      <.pages :if={!@hidden && @page} id={@id <> "-nav"} page={@page} pages={map_size(@known)}
        path={fn n -> url(@first,Map.fetch!(@known,n)) end} more={@more} show_single={assigns[:show_single] || false} />
      <.links :if={!@hidden && !@page} id={@id <> "-nav"}
        previous={@first} next={@next && url(@first,@next)}
        previous_label={gettext("К началу")} next_label={gettext("Далее")} />
    </div>
    """
  end
end
