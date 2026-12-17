defmodule RitmicaWeb.TableCollection do
  @moduledoc "Server-side sorting and paging for fully loaded, scoped table collections."
  use Phoenix.LiveComponent
  use Gettext, backend: Ritmica.Gettext

  @size 25

  attr(:enabled, :boolean, default: nil)
  attr(:rows, :list, required: true)
  attr(:orders, :list, required: true)
  attr(:id, :string, required: true)
  slot(:inner_block, required: true)

  def collection(assigns) do
    assigns =
      assign(
        assigns,
        :paginate,
        if(is_nil(assigns.enabled), do: length(assigns.rows) > @size, else: assigns.enabled)
      )

    ~H"""
    <%= if @paginate do %>
      <.live_component module={__MODULE__} id={@id} rows={@rows} orders={@orders} :let={page_rows}>
        {render_slot(@inner_block, page_rows)}
      </.live_component>
    <% else %>
      {render_slot(@inner_block, @rows)}
    <% end %>
    """
  end

  @impl true
  def update(assigns, socket) do
    reset? = socket.assigns[:rows] != assigns.rows

    requested =
      cond do
        is_nil(socket.assigns[:page]) -> initial_page(assigns.rows, assigns[:reveal_row])
        reset? -> 1
        true -> socket.assigns.page
      end

    socket = socket |> assign(assigns) |> assign_new(:sort, fn -> "" end)
    {:ok, socket |> prepare() |> page(requested)}
  end

  defp initial_page(rows, find) when is_function(find, 1),
    do: div(Enum.find_index(rows, find) || 0, @size) + 1

  defp initial_page(_, _), do: 1

  @impl true
  def handle_event("sort", %{"sort" => sort}, socket) do
    if sort == "" or Enum.any?(socket.assigns.orders, fn {key, _, _} -> key == sort end) do
      {:noreply, socket |> assign(:sort, sort) |> prepare() |> page(1)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("page", %{"page" => raw}, socket) do
    case RitmicaWeb.AdminFields.id(raw) do
      nil -> {:noreply, socket}
      n -> {:noreply, page(socket, n)}
    end
  end

  defp prepare(socket) do
    %{rows: rows, orders: orders, sort: sort} = socket.assigns
    pages = max(1, ceil(length(rows) / @size))

    sorted =
      case Enum.find(orders, fn {key, _, _} -> key == sort end) do
        nil -> rows
        {_, _, key_fun} -> Enum.sort_by(rows, key_fun)
      end

    assign(socket, pages: pages, sorted: sorted)
  end

  defp page(socket, requested) do
    current = requested |> min(socket.assigns.pages) |> max(1)

    assign(socket,
      page: current,
      visible: Enum.slice(socket.assigns.sorted, (current - 1) * @size, @size)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="table-collection">
      <%= if length(@rows) > 1 && @orders != [] do %>
        <RitmicaWeb.Disclosure.section :if={assigns[:sort_disclosure?]} class="table-order-disclosure">
          <:title>{gettext("Сортировка")}</:title>
          <.sort_form id={@id} orders={@orders} sort={@sort} target={@myself} />
        </RitmicaWeb.Disclosure.section>
        <.sort_form :if={!assigns[:sort_disclosure?]} id={@id} orders={@orders} sort={@sort} target={@myself} />
      <% end %>
      {render_slot(@inner_block, @visible)}
      <RitmicaWeb.Pagination.pages id={@id <> "-pages"} page={@page} pages={@pages} target={@myself} />
    </div>
    """
  end

  defp sort_form(assigns) do
    ~H"""
    <form phx-change="sort" phx-target={@target} class="table-order-form">
      <RitmicaWeb.FilterBar.select id={@id <> "-sort"} name="sort" label={gettext("Сортировка")} value={@sort}
        options={[{gettext("По умолчанию"), ""} | Enum.map(@orders, fn {key, label, _} -> {label, key} end)]} />
    </form>
    """
  end
end
