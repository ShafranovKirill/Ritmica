import Config

config :ritmica, RitmicaWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4000],
  check_origin: ["http://localhost:4000", "http://127.0.0.1:4000"],
  server: true

config :ritmica, Ritmica.Repo, pool_size: 5
