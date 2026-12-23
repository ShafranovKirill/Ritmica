defmodule RitmicaWeb.EditorFieldsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias RitmicaWeb.{PhotoGallery, RichDescription, WeeklyHours}

  import Phoenix.Component, only: [sigil_H: 2]

  test "loading presets share accessible status and decorative shapes" do
    for type <- [:calendar, :table, :cards, :form, :dashboard, :list] do
      html = render_component(&RitmicaWeb.Loading.skeleton/1, type: type, label: "Загрузка")
      assert html =~ "work-skeleton-#{type}"
      assert html =~ ~s(role="status")
      assert html =~ ~s(aria-hidden="true")
      assert html =~ "Загрузка"
    end
  end

  test "shared table keeps ready data and renders a skeleton only while loading" do
    ready = render_component(&table_loading_fixture/1, loading: false)
    loading = render_component(&table_loading_fixture/1, loading: true)

    assert ready =~ "Данные таблицы"
    refute ready =~ "work-skeleton-table"
    assert loading =~ "work-skeleton-table"
    assert loading =~ ~s(aria-busy="true")
    refute loading =~ "Данные таблицы"
  end

  defp table_loading_fixture(assigns) do
    ~H"""
    <RitmicaWeb.DataTable.table loading={@loading}>
      <tbody><tr><td>Данные таблицы</td></tr></tbody>
    </RitmicaWeb.DataTable.table>
    """
  end

  test "search shares its icon, accessible error and configurable debounce across pickers" do
    html =
      render_component(&RitmicaWeb.AdminFields.field/1,
        type: "search",
        label: "Название",
        name: "q",
        value: "Пилатес"
      )

    assert html =~ ~s(type="search")
    assert html =~ ~s(value="Пилатес")
    assert html =~ ~s(phx-debounce="300")
    assert html =~ ~s(placeholder="Поиск")
    assert html =~ "ritmica-search-icon"

    picker =
      render_component(&RitmicaWeb.CustomerPicker.search/1,
        id: "pick-client",
        name: "entry[customer_query]",
        value: "Иван",
        error: "Уточните запрос"
      )

    assert picker =~ ~s(name="entry[customer_query]")
    assert picker =~ ~s(phx-debounce="250")
    assert picker =~ ~s(aria-describedby="pick-client-error")
    assert picker =~ ~s(aria-invalid="true")
    assert picker =~ "ritmica-search-icon"
  end

  test "weekly hours preserve independent field prefixes and show an invalid enabled interval" do
    values = %{"1" => %{"enabled" => "true", "from" => "18:00", "to" => "09:00"}}

    html =
      render_component(&WeeklyHours.rows/1,
        id: "studio-x-week",
        name: "spaces[x][opening_hours]",
        values: values,
        error: "Выберите корректный интервал"
      )

    assert html =~ ~s(name="spaces[x][opening_hours][1][enabled]")
    assert html =~ ~s(name="spaces[x][opening_hours][1][to]")
    assert html =~ ~s(id="studio-x-week-1-to")
    assert html =~ ~s(id="studio-x-week-1-to-error")
    assert html =~ "Выберите корректный интервал"
  end

  test "description keeps the submitted field name and escapes the initial value" do
    value = ~s(tiptap:{"type":"doc","content":[{"type":"text","text":"<script>"}]})

    html =
      render_component(&RichDescription.editor/1,
        id: "studio-x-description",
        name: "spaces[x][description]",
        value: value,
        label: "Описание",
        hint: "Подсказка",
        error: "Проверьте описание"
      )

    assert html =~ ~s(name="spaces[x][description]")
    assert html =~ "tiptap:"
    assert html =~ "&lt;script&gt;"
    refute html =~ "<script>"
    assert html =~ ~s(data-hint-id="studio-x-description-hint")
    assert html =~ ~s(data-error-id="studio-x-description-error")
  end

  test "a nested gallery submits a lightweight reference only its own field can resolve" do
    name = "spaces[studio-x][photos]"
    data = "data:image/png;base64," <> Base.encode64(<<137, 80, 78, 71, 13, 10, 26, 10>>)

    socket = %Phoenix.LiveView.Socket{assigns: %{id: "studio-x-gallery", name: name}}

    assert {:reply, %{ref: ref}, ^socket} =
             PhotoGallery.handle_event("stage-photo", %{"data" => data, "ref" => nil}, socket)

    assert {:reply, %{ref: ^ref}, ^socket} =
             PhotoGallery.handle_event("stage-photo", %{"data" => data, "ref" => ref}, socket)

    params = %{"photos_json" => Jason.encode!([%{"ref" => ref}])}
    assert byte_size(params["photos_json"]) < 64
    assert PhotoGallery.decode(params, "photos", name) == %{"photos" => [%{"data" => data}]}

    assert PhotoGallery.decode(params, "photos", "spaces[studio-y][photos]") == %{
             "photos" => :invalid
           }

    assert {:noreply, ^socket} = PhotoGallery.handle_event("drop-photo", %{"ref" => ref}, socket)
    assert PhotoGallery.decode(params, "photos", name) == %{"photos" => :invalid}
  end

  test "two full galleries fit in a small form payload with independent references" do
    image = <<137, 80, 78, 71, 13, 10, 26, 10>> <> :binary.copy(<<0>>, 511_992)
    data = "data:image/png;base64," <> Base.encode64(image)

    gallery_params =
      for id <- ["x", "y"], into: %{} do
        name = "spaces[#{id}][photos]"
        socket = %Phoenix.LiveView.Socket{assigns: %{id: id, name: name}}

        references =
          for _ <- 1..12 do
            assert {:reply, %{ref: ref}, ^socket} =
                     PhotoGallery.handle_event(
                       "stage-photo",
                       %{"data" => data, "ref" => nil},
                       socket
                     )

            %{"ref" => ref}
          end

        {id, %{"photos_json" => Jason.encode!(references)}}
      end

    assert byte_size(data) * 24 > 16_000_000
    assert byte_size(URI.encode_www_form(Jason.encode!(gallery_params))) < 2_500

    for {id, params} <- gallery_params do
      assert PhotoGallery.decode(params, "photos", "spaces[#{id}][photos]") ==
               %{"photos" => List.duplicate(%{"data" => data}, 12)}
    end
  end

  test "nested gallery keeps the JSON suffix on the leaf and hides branch directions" do
    html =
      render_component(&PhotoGallery.render/1,
        id: "studio-x-gallery",
        myself: %Phoenix.LiveComponent.CID{cid: 1},
        name: "spaces[studio-x][photos]",
        photos: [],
        copy_from: "studio-y-gallery"
      )

    assert html =~ ~s(name="spaces[studio-x][photos_json]")
    assert html =~ ~s(data-copy-from="studio-y-gallery")
    refute html =~ "data-directions-photo"
  end
end
