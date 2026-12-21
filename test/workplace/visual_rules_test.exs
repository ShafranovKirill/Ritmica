defmodule Ritmica.VisualRulesTest do
  use ExUnit.Case, async: true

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
