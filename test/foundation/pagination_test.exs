defmodule RitmicaWeb.PaginationTest do
  use ExUnit.Case, async: true
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  @endpoint RitmicaWeb.Endpoint

  defmodule ListLive do
    use Phoenix.LiveView

    def render(assigns) do
      ~H"""
      <.live_component module={RitmicaWeb.TableCollection} id="rows" rows={Enum.to_list(1..53)}
        orders={[{"reverse", "Обратно", &(-&1)}]} :let={rows}>
        <span :for={n <- rows} id={"row-#{n}"}>{n}</span>
      </.live_component>
      """
    end
  end

  test "numbered navigation slices rows, respects boundaries and resets on sorting" do
    {:ok, view, _} = live_isolated(build_conn(), ListLive)
    assert has_element?(view, "#rows-pages-pagination ul > li [aria-current=page]", "1")
    assert has_element?(view, "#row-25")
    refute has_element?(view, "#row-26")
    refute has_element?(view, "#rows-pages-prev")
    render_click(element(view, "#rows-pages-page-3"))
    assert has_element?(view, "#rows-pages-pagination [aria-current=page]", "3")
    assert has_element?(view, "#row-53")
    refute has_element?(view, "#row-50")
    refute has_element?(view, "#rows-pages-next")
    render_click(element(view, "#rows-pages-prev"))
    assert has_element?(view, "#row-26")
    render_change(element(view, ".table-order-form"), %{"sort" => "reverse"})
    assert has_element?(view, "#rows-pages-pagination [aria-current=page]", "1")
    assert has_element?(view, "#row-53")
    refute has_element?(view, "#row-1")
  end
end
