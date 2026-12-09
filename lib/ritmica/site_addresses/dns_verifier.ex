defmodule Ritmica.SiteAddresses.DNSVerifier do
  @moduledoc false

  @timeout 2_500

  def verify(address) do
    target = Application.fetch_env!(:ritmica, :site_dns_target)

    with {:ok, ownership} <- ownership(address),
         {:ok, dns} <- dns(address.host, target) do
      {:ok, %{ownership: ownership, dns: dns, https: https(address.host, target, ownership, dns)}}
    end
  end

  def permanent_dns(host, target, mode, resolver \\ {&:inet_res.resolve/5, &:inet.getaddrs/2}) do
    {resolve, getaddrs} = resolver

    with {:ok, cnames} <- records(host, :cname, resolve) do
      case {cnames, mode} do
        {[], :wildcard} ->
          address_records_match(host, target, resolve, getaddrs)

        {[], :individual_cname} ->
          missing_cname(host, resolve)

        {[_], _} ->
          if state(cnames, &(normalize(to_string(&1)) == normalize(target))) == :verified,
            do: :ok,
            else: {:conflict, :dns_conflict}

        _ ->
          {:conflict, :dns_conflict}
      end
    else
      {:error, _} -> {:retry, :dns_pending}
    end
  end

  defp address_records_match(host, target, resolve, getaddrs) do
    with {:ok, actual} <- addresses(host, resolve) do
      expected =
        Enum.flat_map([:inet, :inet6], fn family ->
          case getaddrs.(String.to_charlist(target), family) do
            {:ok, ips} -> ips
            {:error, _} -> []
          end
        end)

      cond do
        actual == [] or expected == [] -> {:retry, :dns_pending}
        MapSet.subset?(MapSet.new(actual), MapSet.new(expected)) -> :ok
        true -> {:conflict, :dns_conflict}
      end
    else
      {:error, _} -> {:retry, :dns_pending}
    end
  end

  defp missing_cname(host, resolve) do
    case addresses(host, resolve) do
      {:ok, [_ | _]} -> {:conflict, :dns_conflict}
      _ -> {:retry, :dns_pending}
    end
  end

  defp addresses(host, resolve) do
    with {:ok, ipv4} <- records(host, :a, resolve),
         {:ok, ipv6} <- records(host, :aaaa, resolve),
         do: {:ok, ipv4 ++ ipv6}
  end

  defp ownership(%{kind: :subdomain}), do: {:ok, :verified}

  defp ownership(address) do
    with {:ok, records} <- records("_ritmica-verification." <> address.host, :txt) do
      {:ok, state(records, &(:erlang.iolist_to_binary(&1) == address.verification_token))}
    end
  end

  defp dns(host, target) do
    with {:ok, records} <- records(host, :cname) do
      {:ok, state(records, &(normalize(to_string(&1)) == normalize(target)))}
    end
  end

  defp records(host, type, resolve \\ &:inet_res.resolve/5) do
    name = String.to_charlist(normalize(host) <> ".")

    case resolve.(name, :in, type, [], @timeout) do
      {:ok, response} ->
        {:ok,
         for(
           answer <- :inet_dns.msg(response, :anlist),
           :inet_dns.rr(answer, :type) == type,
           normalize(to_string(:inet_dns.rr(answer, :domain))) == normalize(host),
           do: :inet_dns.rr(answer, :data)
         )}

      {:error, :nxdomain} ->
        {:ok, []}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp state([], _), do: :pending

  defp state(records, matching),
    do: if(Enum.any?(records, matching), do: :verified, else: :failed)

  defp https(host, target, :verified, :verified) do
    opts = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      server_name_indication: String.to_charlist(host),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    case :ssl.connect(String.to_charlist(target), 443, opts, @timeout) do
      {:ok, socket} ->
        :ssl.close(socket)
        :verified

      {:error, reason} when reason in [:timeout, :econnrefused, :nxdomain] ->
        :pending

      {:error, _} ->
        :failed
    end
  end

  defp https(_, _, _, _), do: :pending

  defp normalize(host), do: host |> String.trim_trailing(".") |> String.downcase(:ascii)
end
