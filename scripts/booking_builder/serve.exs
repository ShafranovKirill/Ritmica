# Local benchmark app. The fixture and both instances use the same test database.
port = System.fetch_env!("BOOKING_HTTP_PORT") |> String.to_integer()

Application.put_env(
  :ritmica,
  RitmicaWeb.Endpoint,
  Keyword.merge(Application.fetch_env!(:ritmica, RitmicaWeb.Endpoint),
    server: true,
    http: [ip: {127, 0, 0, 1}, port: port]
  )
)

Application.put_env(
  :ritmica,
  Ritmica.Repo,
  Keyword.put(Application.fetch_env!(:ritmica, Ritmica.Repo), :pool_size, 10)
)

Logger.configure(level: :warning)
{:ok, _} = Application.ensure_all_started(:ritmica)
