import Config

if config_env() == :prod do
  if host = System.get_env("PHX_HOST") do
    config :ritmica,
      public_base_url: "https://" <> host,
      public_domain: System.get_env("RITMICA_PUBLIC_DOMAIN", host),
      branding_url: System.get_env("RITMICA_BRANDING_URL", "https://" <> host)
  end

  if secret = System.get_env("SECRET_KEY_BASE") do
    config :ritmica, :client_code_secret, secret
  end

  providers =
    [
      {:call, %{api_id: System.get_env("SMS_RU_API_ID")}},
      {:sms,
       %{
         login: System.get_env("SMS_AERO_LOGIN"),
         api_key: System.get_env("SMS_AERO_API_KEY"),
         sign: System.get_env("SMS_AERO_SIGN")
       }},
      {:vk, %{client_id: System.get_env("VK_ID_CLIENT_ID")}},
      {:telegram,
       %{
         client_id: System.get_env("TELEGRAM_CLIENT_ID"),
         client_secret: System.get_env("TELEGRAM_CLIENT_SECRET")
       }}
    ]
    |> Enum.reject(fn {_, fields} -> Enum.any?(Map.values(fields), &(&1 in [nil, ""])) end)
    |> Map.new()

  config :ritmica, :channel_providers, %{default: providers}

  config :ritmica, Ritmica.Repo,
    url: System.fetch_env!("DATABASE_URL"),
    pool_size: String.to_integer(System.get_env("POOL_SIZE", "10")),
    log: false

  if System.get_env("PHX_SERVER") in ["true", "1"] do
    config :ritmica, RitmicaWeb.Endpoint,
      server: true,
      http: [ip: {0, 0, 0, 0}, port: String.to_integer(System.get_env("PORT", "4000"))],
      url: [host: System.fetch_env!("PHX_HOST"), scheme: "https", port: 443],
      secret_key_base: System.fetch_env!("SECRET_KEY_BASE")
  end
else
  config :ritmica, Ritmica.Repo,
    username: System.get_env("POSTGRES_USER", "postgres"),
    password: System.get_env("POSTGRES_PASSWORD", "postgres"),
    hostname: System.get_env("POSTGRES_HOST", "localhost"),
    port: String.to_integer(System.get_env("POSTGRES_PORT", "5432")),
    database: System.get_env("POSTGRES_DB", "ritmica_#{config_env()}"),
    show_sensitive_data_on_connection_error: false,
    log: false
end
