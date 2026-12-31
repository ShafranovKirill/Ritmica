import Config

config :ritmica, :client_code_secret, "local-client-code-secret"

if config_env() in [:dev, :test] do
  config :ritmica, :relation_cursor_secret, String.duplicate("local-cursor-key-", 4)
  config :ritmica, :email_secret, "local-only-email-secret-do-not-use-in-production"

  config :ritmica, RitmicaWeb.Endpoint,
    secret_key_base: String.duplicate("ritmica-local-only-key-", 4)
end

config :ritmica, ecto_repos: [Ritmica.Repo]

config :ritmica, RitmicaWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  pubsub_server: Ritmica.PubSub,
  live_view: [signing_salt: "6FRXAE1gXguZ"],
  render_errors: [formats: [json: RitmicaWeb.ErrorJSON], layout: false],
  url: [host: "localhost"]

config :ritmica, Oban,
  repo: Ritmica.Repo,
  queues: [default: 5, notifications: 5, payments: 5, analytics: 2, media: 2],
  plugins: [
    {Oban.Plugins.Cron,
     crontab: [
       {"0 10 * * *", Ritmica.Campaigns.Daily, timezone: "Europe/Moscow"},
       {"30 3 * * *", Ritmica.CRM.Nightly, timezone: "Europe/Moscow"},
       {"0 3 * * *", Ritmica.Reports.Nightly, timezone: "Europe/Moscow"},
       {"@reboot", Ritmica.Reports.Nightly},
       {"35 2 * * *", Ritmica.Publication.MediaPrune},
       {"45 2 * * *", Ritmica.Media.Prune},
       {"50 2 * * *", Ritmica.Media.Backfill},
       {"@reboot", Ritmica.Media.Backfill},
       {"* * * * *", Ritmica.Undo.Prune}
     ]}
  ],
  lifeline: [rescue_after: {5, :minutes}]

config :elixir, :time_zone_database, Tzdata.TimeZoneDatabase
config :tzdata, :autoupdate, :disabled
config :phoenix, :json_library, Jason

config :phoenix, :filter_parameters, [
  "personnel",
  "password",
  "secret_key",
  "secret",
  "map_preview",
  "email",
  "address",
  "authorization",
  "phone",
  "tax_id",
  "ogrnip",
  "ogrn",
  "kpp",
  "bank_bik",
  "settlement_account",
  "correspondent_account",
  "q",
  "network_return",
  "code",
  "revision",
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
  "funnel",
  "yclid",
  "ClientID"
]

import_config "#{config_env()}.exs"
