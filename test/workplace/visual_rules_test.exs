defmodule Ritmica.VisualRulesTest do
  use ExUnit.Case, async: true

  require Phoenix.LiveViewTest
  use Phoenix.Component
  alias RitmicaWeb.WorkplaceControls

  defp actions(assigns) do
    ~H"""
    <WorkplaceControls.action_link variant="outline" patch="/panel?a=1" replace>Назад</WorkplaceControls.action_link>
    <WorkplaceControls.action_link variant="primary" navigate="/admin">Компании</WorkplaceControls.action_link>
    <WorkplaceControls.action_link variant="outline" href={{:data, "image/png;base64,AA=="}} download="post.png">Файл</WorkplaceControls.action_link>
    <WorkplaceControls.button variant="danger" type="submit" form="editor" name="choice" value="delete"
      disabled aria-busy="true" phx-disable-with="Удаляем…" phx-target="#editor" phx-click="confirm">Удалить</WorkplaceControls.button>
    """
  end

  test "actions keep navigation, downloads and submit attributes" do
    html =
      actions(%{})
      |> Phoenix.HTML.Safe.to_iodata()
      |> IO.iodata_to_binary()
      |> LazyHTML.from_fragment()

    for selector <- [
          ~s(a.work-button.work-outline[href="/panel?a=1"][data-phx-link="patch"][data-phx-link-state="replace"]),
          ~s(a.work-button.work-primary[href="/admin"][data-phx-link="redirect"]),
          ~s(a[download="post.png"][href="data:image/png;base64,AA=="]),
          ~s(button.work-danger[type="submit"][form="editor"][name="choice"][value="delete"][disabled][aria-busy="true"][phx-disable-with="Удаляем…"][phx-target="#editor"][phx-click="confirm"])
        ] do
      assert [_] = html |> LazyHTML.query(selector) |> LazyHTML.to_tree()
    end
  end

  test "an icon action requires an accessible name" do
    assert_raise ArgumentError, fn ->
      Phoenix.LiveViewTest.render_component(&WorkplaceControls.button/1, variant: "icon")
    end
  end

  test "application buttons use the Ritmica visual variants" do
    files =
      Enum.flat_map(
        [
          "lib/**/*.{ex,heex}",
          "assets/**/*.{js,jsx,ts,tsx,css,scss}",
          "priv/static/workplace/**/*.{js,css}",
          "priv/static/*.{js,css}",
          "priv/static/vendor/staff-description.js"
        ],
        &Path.wildcard/1
      )
      |> Enum.reject(&("node_modules" in Path.split(&1)))

    forbidden =
      ~r/(?:\bvariant|["']?data-style["']?)\s*[:=]\s*\{?\s*["']ghost["']|\bvariant\s*\?\?\s*["']ghost["']|\bghost\s*:\s*["']/

    violations = Enum.filter(files, &Regex.match?(forbidden, File.read!(&1)))
    assert violations == [], "Forbidden button variant in #{inspect(violations)}"
  end

  test "workplace layouts and styles keep the burgundy brand assets out of the admin UI" do
    files =
      Path.wildcard("priv/static/workplace/*.{css,js}") ++
        ~w(priv/static/workplace.css priv/static/work_schedule.css lib/ritmica_web/components/workplace_layout.ex)

    for path <- files do
      refute File.read!(path) =~
               ~r/#48010c|--brand-(burgundy|selected)|brand\/ritmica(-icon)?\.svg/i,
             "Burgundy branding in #{path}"
    end
  end

  test "workplace styles take color literals from the theme palettes" do
    styles =
      Path.wildcard("priv/static/workplace/*.css") ++
        ~w(priv/static/workplace.css priv/static/work_schedule.css priv/static/staff_profile.css)

    components =
      Enum.reject(
        styles,
        &(Path.basename(&1) in ~w(theme.css status-colors.css salad-utilities.css))
      )

    literal = ~r/#[[:xdigit:]]{3,8}\b|\brgba?\(\s*[\d.]/

    for path <- components do
      for [_, declarations] <- Regex.scan(~r/\{([^{}]*)\}/, File.read!(path)) do
        refute Regex.match?(literal, declarations), "Hard-coded color in #{path}: #{declarations}"
      end
    end
  end
end
