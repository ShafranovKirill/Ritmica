import Config

config :ritmica, :client_code_secret, "local-client-code-secret"

config :ritmica, ecto_repos: [Ritmica.Repo]

config :ritmica, RitmicaWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  pubsub_server: Ritmica.PubSub,
  render_errors: [formats: [json: RitmicaWeb.ErrorJSON], layout: false],
  url: [host: "localhost"]

config :ritmica, Oban,
  repo: Ritmica.Repo,
  queues: [default: 5, notifications: 5, payments: 5, analytics: 2],
  lifeline: [rescue_after: {5, :minutes}]

config :elixir, :time_zone_database, Tzdata.TimeZoneDatabase
config :tzdata, :autoupdate, :disabled
config :phoenix, :json_library, Jason

config :phoenix, :filter_parameters, [
  "password",
  "phone",
  "code",
  "state",
  "token",
  "feed",
  "invite",
  "name",
  "comment",
  "device_id",
  "ticket",
  "reference",
  "attribution",
  "yclid",
  "ClientID"
]

import_config "#{config_env()}.exs"
