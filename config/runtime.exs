import Config

config :ritmica,
       :journal_windows_ui,
       System.get_env("RITMICA_JOURNAL_WINDOWS_UI", "true") != "false"

case System.get_env("RITMICA_PERMANENT_ADDRESS_MODE", "disabled") do
  "disabled" -> config :ritmica, :permanent_address_mode, :disabled
  "wildcard" -> config :ritmica, :permanent_address_mode, :wildcard
  "individual_cname" -> config :ritmica, :permanent_address_mode, :individual_cname
  _ -> raise "invalid RITMICA_PERMANENT_ADDRESS_MODE"
end

if target = System.get_env("RITMICA_SITE_DNS_TARGET") do
  config :ritmica, :site_dns_target, target

  if config_env() == :prod,
    do: config(:ritmica, :site_address_verifier, Ritmica.SiteAddresses.DNSVerifier)
end

# Both SeaweedFS and AWS S3 use the same private-bucket interface.
if bucket = System.get_env("RITMICA_S3_BUCKET") do
  region = System.get_env("AWS_REGION", "us-east-1")
  default_endpoint = "https://s3.#{region}.amazonaws.com"
  endpoint = System.get_env("RITMICA_S3_ENDPOINT", default_endpoint)

  config :ritmica, :media_s3, %{
    bucket: bucket,
    region: region,
    endpoint: endpoint,
    browser_endpoint: System.get_env("RITMICA_S3_BROWSER_ENDPOINT", endpoint),
    access_key_id: System.fetch_env!("AWS_ACCESS_KEY_ID"),
    secret_access_key: System.fetch_env!("AWS_SECRET_ACCESS_KEY"),
    security_token: System.get_env("AWS_SESSION_TOKEN"),
    virtual_host: System.get_env("RITMICA_S3_VIRTUAL_HOST", "false") == "true"
  }
end

if config_env() == :prod do
  config :ritmica, :provision_dns, true

  if host = System.get_env("PHX_HOST") do
    config :ritmica,
      public_base_url: "https://" <> host,
      public_domain: System.get_env("RITMICA_PUBLIC_DOMAIN", host),
      branding_url: System.get_env("RITMICA_BRANDING_URL", "https://" <> host)
  end

  if secret = System.get_env("SECRET_KEY_BASE") do
    config :ritmica, :client_code_secret, secret
  end

  config :ritmica, :email_secret, System.get_env("RITMICA_EMAIL_SECRET")

  if username = System.get_env("POSTBOX_SMTP_USERNAME") do
    config :ritmica, :postbox, %{
      username: username,
      password: System.fetch_env!("POSTBOX_SMTP_PASSWORD")
    }
  end

  config :ritmica, :postbox_reports, %{
    token: System.get_env("RITMICA_POSTBOX_REPORT_TOKEN"),
    identity_id: System.get_env("RITMICA_POSTBOX_IDENTITY_ID")
  }

  if url = System.get_env("RITMICA_STAFF_INVITATION_URL") do
    config :ritmica, :staff_invitation_url, url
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
    config :ritmica, :relation_cursor_secret, System.fetch_env!("SECRET_KEY_BASE")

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

if config_env() == :dev and System.get_env("RITMICA_DEMO_CONTAINER") == "1" do
  config :ritmica, RitmicaWeb.Endpoint, http: [ip: {0, 0, 0, 0}, port: 4000]
end

if config_env() == :test and System.get_env("RITMICA_BROWSER") == "1" do
  config :ritmica, RitmicaWeb.Endpoint,
    server: true,
    http: [ip: {127, 0, 0, 1}, port: 4000],
    url: [host: "localhost", port: 4000]

  config :ritmica, :public_request_hosts, ["www.example.com", "localhost"]
end

# The optional fan-out probe serializes up to 200 views on one Sandbox owner.
if config_env() == :test and System.get_env("TAB_LOAD") == "1" do
  config :ritmica, Ritmica.Repo, queue_target: 5_000, ownership_timeout: 300_000
end

if System.get_env("RITMICA_AVAILABILITY_REBUILD") == "true" do
  oban = Application.fetch_env!(:ritmica, Oban)
  cron = {"* * * * *", Ritmica.Scheduling.AvailabilityRecovery, args: %{version: 2, after: 0}}

  plugins =
    Keyword.update!(oban[:plugins], Oban.Plugins.Cron, fn opts ->
      Keyword.update!(opts, :crontab, &[cron | &1])
    end)

  config :ritmica, Oban, queues: Keyword.put(oban[:queues], :availability, 2), plugins: plugins
end
