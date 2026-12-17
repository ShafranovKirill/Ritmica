# mix run --no-start development/architecture/performance/visual-fixtures.exs
File.mkdir_p!("tmp/v8")

for theme <- ["light", "dark"], kind <- ["custom", "floating"] do
  html =
    RitmicaWeb.BookingEmbed.code(
      "http://sorella-space.example.test:4000/form",
      "modal",
      %{"trigger" => kind},
      %{"theme" => %{"color" => "#337799", "palette" => theme}},
      1,
      "http://sorella-space.example.test:4000/work-assets"
    )

  File.write!("tmp/v8/#{theme}#{kind}.html", html)
end
