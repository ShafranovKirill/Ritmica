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
  attr(:known, :map, default: nil)

  def pages(assigns) do
    assigns =
      assign(
        assigns,
        :previous,
        if(assigns.known && !Map.has_key?(assigns.known, assigns.page - 1),
          do: 1,
          else: assigns.page - 1
        )
      )

    ~H"""
    <.navigation :if={@pages > 1} id={@id}>
      <.pagination_item :if={@page > 1} class="table-page-direction">
        <.step id={@id <> "-prev"} n={@previous} path={@path} target={@target} label={if @previous == @page-1,do: gettext("Назад"),else: gettext("К началу")} />
      </.pagination_item>
      <%= if @pages > 1 do %>
        <.pagination_item :for={n <- numbers(@page, @pages)} :if={n == :gap || !@known || Map.has_key?(@known,n)}>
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
        <RitmicaWeb.WorkplaceControls.action_link patch={@previous} variant="outline">{@previous_label}</RitmicaWeb.WorkplaceControls.action_link>
      </.pagination_item>
      <.pagination_item :if={@next}>
        <RitmicaWeb.WorkplaceControls.action_link patch={@next} variant="outline">{@next_label}</RitmicaWeb.WorkplaceControls.action_link>
      </.pagination_item>
    </.navigation>
    """
  end

  defp step(assigns) do
    number = assigns[:number]

    assigns =
      assign(assigns,
        class: if(number, do: "table-page-number"),
        aria: if(number, do: gettext("Страница %{n}", n: assigns.n))
      )

    ~H"""
    <RitmicaWeb.WorkplaceControls.action_link variant="outline" :if={@path} id={@id} patch={@path.(@n)} class={@class} aria-label={@aria}>{@label}</RitmicaWeb.WorkplaceControls.action_link>
    <RitmicaWeb.WorkplaceControls.button :if={@target} id={@id} type="button" variant="outline" class={@class}
      aria-label={@aria} phx-click="page" phx-value-page={@n} phx-target={@target}>{@label}</RitmicaWeb.WorkplaceControls.button>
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

    known =
      case assigns[:trail] do
        %{current: ^current, previous: prev} when map_size(prev) > 0 and map_size(known) == 1 ->
          last = Enum.max(Map.keys(prev))
          Map.merge(known, prev) |> Map.put(last + 1, current)

        _ ->
          known
      end

    page = Enum.find_value(known, fn {n, cursor} -> if cursor == current, do: n end)

    if connected?(socket) && assigns[:empty] && current != %{} do
      n = if page && Map.has_key?(known, page - 1), do: page - 1, else: 1
      send(self(), {:empty_registry, current, step_url(assigns.first, assigns[:trail], known, n)})
    end

    {known, more} =
      cond do
        is_nil(page) -> {known, false}
        is_nil(next) -> {truncate(known, page), false}
        known[page + 1] == next -> {known, socket.assigns[:more] || false}
        true -> {Map.put(truncate(known, page), page + 1, next), true}
      end

    {:ok,
     socket
     |> assign(assigns)
     |> assign(
       known: known,
       pages: Enum.max(Map.keys(known)),
       page: page,
       next: next,
       more: more,
       hidden: false,
       trail: assigns[:trail]
     )}
  end

  def recover(socket, current, to) do
    if normalize(Map.take(socket.assigns.params, Map.keys(current))) == current,
      do: {:noreply, push_patch(socket, to: to, replace: true)},
      else: {:noreply, socket}
  end

  defp step_url(first, _, _, 1), do: first

  defp step_url(first, trail, known, n) do
    url(first, Map.fetch!(known, n)) |> RitmicaWeb.PageTrail.link(trail, known, n)
  end

  defp truncate(known, page), do: Map.filter(known, fn {n, _} -> n <= page end)

  defp normalize(nil), do: nil
  defp normalize(map), do: Map.new(map, fn {k, v} -> {k, to_string(v)} end)

  attr(:id, :string, required: true)
  attr(:result, :map, required: true)
  attr(:first, :string, required: true)
  attr(:param, :string, default: "page")

  def bounded(assigns) do
    ~H"""
    <.pages id={@id} page={@result.page} pages={if @result.more, do: @result.page+1, else: @result.page}
      more={@result.more} path={fn n -> if n==1, do: @first, else: url(@first,%{@param => n}) end} />
    """
  end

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
      <.pages :if={!@hidden && @page} id={@id <> "-nav"} page={@page} pages={@pages} known={@known}
        path={fn n -> step_url(@first,@trail,@known,n) end} more={@more} />
      <.links :if={!@hidden && !@page} id={@id <> "-nav"}
        previous={@first} next={@next && url(@first,@next)}
        previous_label={gettext("К началу")} next_label={gettext("Далее")} />
    </div>
    """
  end
end
