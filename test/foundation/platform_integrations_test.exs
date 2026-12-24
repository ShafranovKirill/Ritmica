defmodule Ritmica.PlatformIntegrationsTest do
  use Ritmica.DataCase, async: false
  use Oban.Testing, repo: Ritmica.Repo
  alias Ritmica.{Organizations, PlatformIntegrations, SiteAddresses}
  alias SiteAddresses.RegRu

  defmodule Provider do
    def post_json(
          "https://suggestions.dadata.ru/suggestions/api/4_1/rs/suggest/address",
          %{query: "Москва", count: 5},
          [{"authorization", "Token local-test"}]
        ) do
      {:ok, %{"suggestions" => [%{"value" => "г Москва"}]}}
    end

    def post_json(
          "https://suggestions.dadata.ru/suggestions/api/4_1/rs/suggest/address",
          %{query: "Москва", count: 1},
          [{"authorization", "Token " <> token}]
        ) do
      send(self(), {:checked_dadata, token})
      if callback = Process.delete(:during_check), do: callback.()

      if token == "local-test",
        do: {:ok, %{"suggestions" => []}},
        else: {:error, :rejected}
    end

    def post_json(_, %{query: query, count: 1}, [{"authorization", "Token local-test"}])
        when query in ["Пермь", "Омск", "Таймаут"] do
      case query do
        "Таймаут" ->
          {:error, :timeout}

        "Пермь" ->
          {:ok,
           %{
             "suggestions" => [
               %{
                 "value" => query,
                 "data" => %{
                   "timezone" => "Asia/Yekaterinburg",
                   "geo_lat" => "58.01",
                   "geo_lon" => "56.25",
                   "qc_geo" => "4"
                 }
               }
             ]
           }}

        "Омск" ->
          {:ok,
           %{"suggestions" => [%{"value" => query, "data" => %{"timezone" => "unknown/zone"}}]}}
      end
    end

    def post("https://api.reg.ru/api/regru2/get_user_id", %{
          username: "test",
          password: password,
          input_format: "json",
          output_format: "json",
          input_data: "{}"
        }) do
      send(self(), :checked_reg_ru)

      if password == "test-secret",
        do: {:ok, %{"result" => "success", "answer" => %{"user_id" => 0}}},
        else: {:ok, %{"result" => "error", "error_code" => "ACCESS_DENIED_FROM_IP"}}
    end

    def post(url, %{input_data: json}) do
      %{"domains" => [%{"dname" => zone}], "password" => "test-secret"} = Jason.decode!(json)
      method = Path.basename(url)
      send(self(), {:reg_ru, method})

      if Process.get(:reg_ru_timeout) == method do
        {:error, :timeout}
      else
        fields =
          if method == "get_resource_records",
            do: %{"rrs" => Process.get(:records, [])},
            else: %{}

        {:ok,
         %{
           "result" => "success",
           "answer" => %{
             "domains" => [Map.merge(fields, %{"dname" => zone, "result" => "success"})]
           }
         }}
      end
    end
  end

  test "address suggestions use the operator token on the server" do
    Application.put_env(:ritmica, :dadata_http, Provider)
    on_exit(fn -> Application.delete_env(:ritmica, :dadata_http) end)
    assert {:error, _} = PlatformIntegrations.suggest("Москва")

    assert {:ok, row} =
             PlatformIntegrations.save(operator().id, "dadata", %{
               "token" => "local-test",
               "secret" => "local-test-secret"
             })

    refute row.payload =~ "local-test"

    assert {:ok, %{"token" => "local-test", "secret" => "local-test-secret"}} =
             PlatformIntegrations.credentials("dadata")

    assert {:ok, ["г Москва"]} = PlatformIntegrations.suggest("Москва")
  end

  test "address selection resolves a valid IANA zone, preserves manual input and survives provider errors" do
    Application.put_env(:ritmica, :dadata_http, Provider)
    on_exit(fn -> Application.delete_env(:ritmica, :dadata_http) end)
    actor = operator()
    %{owner: owner, org: org} = business(actor, "address-zone")
    {:ok, _} = PlatformIntegrations.save(actor.id, "dadata", %{"token" => "local-test"})

    assert {:ok, %{point: %{lat: 58.01, lon: 56.25, precise: false}}} =
             PlatformIntegrations.address_details(owner.id, org.id, "Пермь")

    assert {:error, :suggestions_unavailable} =
             PlatformIntegrations.address_details(owner.id, org.id, "Таймаут")

    assert {:ok, %{point: nil}} = PlatformIntegrations.address_details(owner.id, org.id, "Омск")
    resolve = &PlatformIntegrations.resolve_address_zone(owner.id, org.id, &1, &2, &3)
    assert {:ok, {:suggested, "Asia/Yekaterinburg"}} = resolve.("Пермь", "Пермь", nil)
    assert {:ok, {:manual, "Europe/Moscow"}} = resolve.("Пермь", "Пермь", "Europe/Moscow")
    assert {:ok, :manual_required} = resolve.("Омск", "Омск", nil)
    assert {:ok, :manual_required} = resolve.("Таймаут", "Таймаут", nil)
    assert {:error, :stale_address} = resolve.("Пермь", "Омск", nil)
    assert {:error, :invalid_zone} = resolve.("Омск", "Омск", "invalid")
  end

  test "manual point follows only the verified address" do
    s = Ritmica.SchedulingFixtures.studio()
    save = &Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, &1)
    point = %{"lat" => "48.85", "lon" => "2.35", "address" => "Paris", "source" => "manual"}
    assert {:ok, %{map_point: nil}} = save.(%{address: "Paris", map_point: point})

    assert {:ok, %{map_point: %{"lat" => 48.85}}} =
             save.(%{map_point: Map.put(point, "confirmed", "on")})

    assert {:ok, %{map_point: %{"lon" => 2.35}}} = save.(%{landmarks: "Gate"})
    assert {:ok, %{map_point: nil}} = save.(%{address: "Москва"})
  end

  test "connection checks require operator access and leave stored credentials untouched" do
    actor = operator()
    %{owner: owner} = business(actor, "connection-check")

    for key <- [:dadata_http, :reg_ru_http] do
      previous = Application.fetch_env(:ritmica, key)
      Application.put_env(:ritmica, key, Provider)

      on_exit(fn ->
        case previous do
          {:ok, old} -> Application.put_env(:ritmica, key, old)
          :error -> Application.delete_env(:ritmica, key)
        end
      end)
    end

    assert {:error, :forbidden} =
             PlatformIntegrations.check_connection(owner.id, "dadata", %{"token" => "local-test"})

    refute_receive {:checked_dadata, _}, 0

    assert {:error, :credentials_unavailable} =
             PlatformIntegrations.check_connection(actor.id, "dadata", %{"token" => ""})

    assert :ok =
             PlatformIntegrations.check_connection(actor.id, "dadata", %{"token" => "local-test"})

    assert_receive {:checked_dadata, "local-test"}
    refute PlatformIntegrations.configured?("dadata")

    assert {:ok, _} = PlatformIntegrations.save(actor.id, "dadata", %{"token" => "local-test"})

    assert {:error, :rejected} =
             PlatformIntegrations.check_connection(actor.id, "dadata", %{"token" => "other-token"})

    assert_receive {:checked_dadata, "other-token"}
    assert :ok = PlatformIntegrations.check_connection(actor.id, "dadata", %{})
    assert_receive {:checked_dadata, "local-test"}

    assert {:error, :invalid_settings} =
             PlatformIntegrations.check_connection(actor.id, "regru", %{"username" => "test"})

    refute_receive :checked_reg_ru, 0

    assert {:error, :ip_denied} =
             PlatformIntegrations.check_connection(actor.id, "regru", %{
               "username" => "test",
               "password" => "denied-ip"
             })

    assert_receive :checked_reg_ru

    assert :ok =
             PlatformIntegrations.check_connection(actor.id, "regru", %{
               "username" => "test",
               "password" => "test-secret"
             })

    assert_receive :checked_reg_ru
    refute PlatformIntegrations.configured?("regru")
  end

  test "credential undo checks actor, current access, latest event and expiry; both writes are audited" do
    actor = operator()
    other = operator()
    provider = "dadata"

    assert {:ok, {_, first}} =
             PlatformIntegrations.save_with_undo(actor.id, provider, %{"token" => "original"})

    assert {:error, :forbidden} = PlatformIntegrations.undo_save(other.id, first)

    assert {:ok, {_, second}} =
             PlatformIntegrations.save_with_undo(actor.id, provider, %{"token" => "updated"})

    assert {:error, :undo_conflict} = PlatformIntegrations.undo_save(actor.id, first)

    assert {:error, :undo_conflict} =
             PlatformIntegrations.undo_save(actor.id, %{
               second
               | expires: System.monotonic_time(:second) - 1
             })

    assert {:ok, %{"token" => "updated"}} = PlatformIntegrations.credentials(provider)

    Repo.update!(Ecto.Changeset.change(actor, operator: false))
    assert {:error, :forbidden} = PlatformIntegrations.undo_save(actor.id, second)
    Repo.update!(Ecto.Changeset.change(Repo.reload!(actor), operator: true))

    assert {:ok, :undone} = PlatformIntegrations.undo_save(actor.id, second)
    assert {:ok, %{"token" => "original"}} = PlatformIntegrations.credentials(provider)
    assert {:error, :undo_conflict} = PlatformIntegrations.undo_save(actor.id, second)
    assert {:error, :undo_conflict} = PlatformIntegrations.undo_save(actor.id, first)
    assert Repo.get_by!(Ritmica.Audit, action: "integration.dadata.undone").actor_id == actor.id

    assert {:ok, {_, created}} =
             PlatformIntegrations.save_with_undo(actor.id, "regru", %{
               "username" => "login",
               "password" => "local"
             })

    assert {:ok, :undone} = PlatformIntegrations.undo_save(actor.id, created)
    refute PlatformIntegrations.configured?("regru")
  end

  test "only saved credential checks persist safe results and settings changes invalidate them" do
    actor = operator()
    Application.put_env(:ritmica, :dadata_http, Provider)
    on_exit(fn -> Application.delete_env(:ritmica, :dadata_http) end)

    assert {:error, :forbidden} = PlatformIntegrations.connection_states(account().id)
    assert {:ok, %{}} = PlatformIntegrations.connection_states(actor.id)

    assert {:ok, _} = PlatformIntegrations.save(actor.id, "dadata", %{"token" => "local-test"})

    assert {:ok, %{"dadata" => %{check_status: nil, checked_at: nil}}} =
             PlatformIntegrations.connection_states(actor.id)

    assert :ok = PlatformIntegrations.check_saved_connection(actor.id, "dadata")

    assert {:ok,
            %{"dadata" => %{check_status: :ok, checked_at: %DateTime{} = checked_at}} = states} =
             PlatformIntegrations.connection_states(actor.id)

    assert {:error, :rejected} =
             PlatformIntegrations.check_draft_connection(actor.id, "dadata", %{"token" => "bad"})

    assert {:error, :invalid_settings} =
             PlatformIntegrations.check_draft_connection(actor.id, "dadata", %{"token" => ""})

    assert {:ok, ^states} = PlatformIntegrations.connection_states(actor.id)

    assert {:ok, {_, receipt}} =
             PlatformIntegrations.save_with_undo(actor.id, "dadata", %{"token" => "bad"})

    assert {:ok, %{"dadata" => %{check_status: nil, checked_at: nil}}} =
             PlatformIntegrations.connection_states(actor.id)

    assert {:error, :rejected} = PlatformIntegrations.check_saved_connection(actor.id, "dadata")

    assert {:ok, %{"dadata" => %{check_status: :rejected, checked_at: %DateTime{}}}} =
             PlatformIntegrations.connection_states(actor.id)

    assert {:ok, :undone} = PlatformIntegrations.undo_save(actor.id, receipt)

    assert {:ok, %{"dadata" => %{check_status: :ok, checked_at: ^checked_at}}} =
             PlatformIntegrations.connection_states(actor.id)
  end

  test "an in-flight saved check cannot overwrite changed or restored settings" do
    actor = operator()
    Application.put_env(:ritmica, :dadata_http, Provider)
    on_exit(fn -> Application.delete_env(:ritmica, :dadata_http) end)

    assert {:ok, _} = PlatformIntegrations.save(actor.id, "dadata", %{"token" => "local-test"})

    Process.put(:during_check, fn ->
      assert {:ok, _} = PlatformIntegrations.save(actor.id, "dadata", %{"token" => "changed"})
    end)

    assert {:error, :stale_settings} =
             PlatformIntegrations.check_saved_connection(actor.id, "dadata")

    assert {:ok, %{"dadata" => %{check_status: nil, checked_at: nil}}} =
             PlatformIntegrations.connection_states(actor.id)

    Process.put(:during_check, fn ->
      assert {:ok, {_, receipt}} =
               PlatformIntegrations.save_with_undo(actor.id, "dadata", %{"token" => "other"})

      assert {:ok, :undone} = PlatformIntegrations.undo_save(actor.id, receipt)
    end)

    assert {:error, :stale_settings} =
             PlatformIntegrations.check_saved_connection(actor.id, "dadata")

    assert {:ok, %{"dadata" => %{check_status: nil, checked_at: nil}}} =
             PlatformIntegrations.connection_states(actor.id)
  end

  test "production provisioning creates only missing CNAME records and never overwrites a conflict" do
    actor = operator()
    %{org: org, owner: owner} = business(actor, "integration-studio")

    for {key, value} <- [
          provision_dns: true,
          reg_ru_http: Provider,
          site_dns_target: "ingress.example.test"
        ] do
      previous = Application.fetch_env(:ritmica, key)
      Application.put_env(:ritmica, key, value)

      on_exit(fn ->
        case previous do
          {:ok, old} -> Application.put_env(:ritmica, key, old)
          :error -> Application.delete_env(:ritmica, key)
        end
      end)
    end

    creds = %{"username" => "test", "password" => "test-secret"}
    assert {:error, :forbidden} = PlatformIntegrations.save(owner.id, "regru", creds)
    assert {:ok, _} = PlatformIntegrations.save(actor.id, "regru", creds)
    refute Repo.get!(PlatformIntegrations, "regru").payload =~ "test-secret"
    assert {:ok, _} = Organizations.set_blocks(actor.id, org.id, [:online_booking])
    assert {:ok, address} = SiteAddresses.claim(actor.id, org.id, :subdomain, "test-studio")
    assert [job] = all_enqueued(worker: RegRu)
    Process.put(:reg_ru_timeout, "get_resource_records")
    assert {:error, :dns_provisioning_pending} = RegRu.perform(job)
    assert_received {:reg_ru, "get_resource_records"}
    refute_received {:reg_ru, "add_cname"}
    refute Repo.reload!(address).primary
    refute Repo.reload!(address).dns == :verified

    Process.delete(:reg_ru_timeout)
    assert :ok = RegRu.perform(job)
    assert_receive {:reg_ru, "add_cname"}
    assert Repo.reload!(address).primary

    Process.put(:records, [
      %{"subname" => "test-studio", "rectype" => "CNAME", "content" => "ingress.example.test."}
    ])

    assert :ok = RegRu.perform(job)
    refute_receive {:reg_ru, "add_cname"}, 0

    Process.put(:records, [
      %{"subname" => "test-studio", "rectype" => "A", "content" => "192.0.2.1"}
    ])

    assert {:error, _} = RegRu.perform(job)
    refute_receive {:reg_ru, "add_cname"}, 0

    assert {:ok, next} = SiteAddresses.change_subdomain(actor.id, org.id, "new-studio")
    assert Repo.reload!(address).primary
    next_job = Enum.find(all_enqueued(worker: RegRu), &(&1.args["address_id"] == next.id))
    Process.put(:records, [])
    assert :ok = RegRu.perform(next_job)
    assert Repo.reload!(next).primary
    assert :ok = RegRu.perform(job)
    refute Repo.reload!(address).primary
  end
end
