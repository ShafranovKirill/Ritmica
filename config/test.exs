import Config

config :ritmica, Ritmica.Repo, pool: Ecto.Adapters.SQL.Sandbox, pool_size: 10
config :ritmica, RitmicaWeb.Endpoint, server: false
config :ritmica, Oban, testing: :manual
config :logger, level: :warning

config :ritmica, :site_address_verifier, Ritmica.TestSiteAddressVerifier

config :ritmica, :public_request_hosts, ["www.example.com"]

config :ritmica, :service_profile, System.get_env("RELATIONS_SERVICE")
config :ritmica, :money_profile, System.get_env("RELATIONS_MONEY")
config :ritmica, :visits_profile, System.get_env("RELATIONS_VISITS")
