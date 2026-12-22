defmodule RitmicaWeb.Runtime do
  @moduledoc "Endpoint lifecycle and providers installed before the supervision tree starts."
  def endpoint do
    Application.put_env(:ritmica, :signing_config, &RitmicaWeb.Endpoint.config/1)
    Application.put_env(:ritmica, :base_url, &RitmicaWeb.Endpoint.url/0)

    RitmicaWeb.Endpoint
  end

  def journal_relay, do: RitmicaWeb.JournalRelay
  defdelegate config_change(changed, removed), to: RitmicaWeb.Endpoint
end
