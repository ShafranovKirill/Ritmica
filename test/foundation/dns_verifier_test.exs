defmodule Ritmica.DNSVerifierTest do
  use ExUnit.Case, async: true

  alias Ritmica.SiteAddresses.DNSVerifier

  @host "studio.example.test"
  @target "route.example.test"
  @ipv4 {192, 0, 2, 1}
  @ipv6 {0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}

  test "an individual CNAME succeeds only when it points at the expected host" do
    assert :ok ==
             verify(:individual_cname, %{cname: [~c"Route.EXAMPLE.test."]})

    assert {:conflict, :dns_conflict} ==
             verify(:individual_cname, %{cname: [~c"other.example.test."]})

    assert {:retry, :dns_pending} == verify(:individual_cname, %{cname: {:error, :servfail}})
  end

  test "wildcard accepts the expected A and AAAA records and rejects a mixed answer" do
    assert :ok == verify(:wildcard, %{a: [@ipv4], aaaa: [@ipv6]})

    assert {:conflict, :dns_conflict} ==
             verify(:wildcard, %{a: [@ipv4, {192, 0, 2, 2}], aaaa: [@ipv6]})
  end

  defp verify(mode, responses) do
    resolve = fn ~c"studio.example.test." = name, :in, type, [], _timeout ->
      case Map.get(responses, type, []) do
        {:error, _} = error ->
          error

        records ->
          answers =
            for value <- records, do: :inet_dns.make_rr(domain: name, type: type, data: value)

          {:ok, :inet_dns.make_msg(anlist: answers)}
      end
    end

    getaddrs = fn
      ~c"route.example.test", :inet -> {:ok, [@ipv4]}
      ~c"route.example.test", :inet6 -> {:ok, [@ipv6]}
    end

    DNSVerifier.permanent_dns(@host, @target, mode, {resolve, getaddrs})
  end
end
