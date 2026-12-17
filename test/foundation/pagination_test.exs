defmodule RitmicaWeb.PaginationTest do
  use ExUnit.Case, async: true
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  @endpoint RitmicaWeb.Endpoint

  defmodule ListLive do
    use Phoenix.LiveView

    def mount(_, _, socket), do: {:ok, assign(socket, count: 61)}
    def handle_info(n, socket), do: {:noreply, assign(socket, count: n)}

    def render(assigns) do
      ~H"""
      <.live_component module={RitmicaWeb.TableCollection} id="rows" rows={Enum.to_list(1..@count//1)}
        orders={[{"reverse", "Обратно", &(-&1)}]} :let={rows}>
        <span :for={n <- rows} id={"row-#{n}"}>{n}</span>
      </.live_component>
      """
    end
  end

  test "a bounded trail restores the preceding page beyond the first ten cursors" do
    alias RitmicaWeb.{PageTrail, Pagination}
    first = "/feed?branch=2"
    known = Map.new(2..15, fn n -> {n, %{"before" => to_string(n * 30)}} end) |> Map.put(1, %{})
    link = PageTrail.link(first <> "&before=450", %{actor: 7}, known, 15)
    params = URI.decode_query(URI.parse(link).query)
    {_, trail} = PageTrail.read(params, link, 7)
    assert map_size(trail.previous) == 10
    assert {%{"branch" => "2"}, _} = PageTrail.read(params, link, 8)

    {:ok, socket} =
      Pagination.update(
        %{id: "feed", trail: trail, first: first, current: known[15], next: nil},
        %Phoenix.LiveView.Socket{}
      )

    assert socket.assigns.page == 15
    assert socket.assigns.known[14] == known[14]
    assert render_component(Pagination, socket.assigns) =~ "before=420"
  end

  test "all rows through thirty, previous page on deletion, back and forth" do
    {:ok, view, _} = live_isolated(build_conn(), ListLive)
    render_click(element(view, "#rows-pages-page-3"))
    send(view.pid, 60)
    assert has_element?(view, "#row-60")
    refute has_element?(view, "#rows-pages-next")

    for n <- [0, 1, 25, 26, 30, 31] do
      send(view.pid, n)

      assert length(
               Enum.to_list(LazyHTML.query(LazyHTML.from_fragment(render(view)), "[id^=row-]"))
             ) == min(n, 30)

      assert has_element?(view, "#rows-pages-pagination") == n > 30
    end

    render_click(element(view, "#rows-pages-next"))
    assert has_element?(view, "#row-31")
    render_click(element(view, "#rows-pages-prev"))
    assert has_element?(view, "#row-30")
    refute has_element?(view, "#row-31")
  end

  test "numbered navigation slices rows, respects boundaries and resets on sorting" do
    {:ok, view, _} = live_isolated(build_conn(), ListLive)
    assert has_element?(view, "#rows-pages-pagination ul > li [aria-current=page]", "1")
    assert has_element?(view, "#row-30")
    refute has_element?(view, "#row-31")
    refute has_element?(view, "#rows-pages-prev")
    render_click(element(view, "#rows-pages-page-3"))
    assert has_element?(view, "#rows-pages-pagination [aria-current=page]", "3")
    assert has_element?(view, "#row-61")
    refute has_element?(view, "#row-50")
    refute has_element?(view, "#rows-pages-next")
    render_click(element(view, "#rows-pages-prev"))
    assert has_element?(view, "#row-31")
    render_change(element(view, ".table-order-form"), %{"sort" => "reverse"})
    assert has_element?(view, "#rows-pages-pagination [aria-current=page]", "1")
    assert has_element?(view, "#row-61")
    refute has_element?(view, "#row-1")
  end
end
