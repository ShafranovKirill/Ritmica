defmodule Ritmica.SiteAddresses.Host do
  @moduledoc false
  def dns_mode,
    do: if(Application.get_env(:ritmica, :provision_dns, false), do: :automatic, else: :local)

  def canonical_host?(host) do
    host = String.downcase(host)
    canonical = String.downcase(URI.parse(Ritmica.PublicURL.base_url()).host || "")

    host == canonical or
      host in Application.get_env(:ritmica, :public_request_hosts, [])
  end
end
