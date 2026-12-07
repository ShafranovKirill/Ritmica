defmodule Ritmica.SiteAddresses.RegRu do
  use Oban.Worker,
    queue: :default,
    max_attempts: 20,
    unique: [period: :infinity, states: [:available, :scheduled, :executing, :retryable]]

  alias Ritmica.{PlatformIntegrations, SiteAddresses, Repo}

  def enqueue(actor, %{kind: :subdomain, id: id}) do
    if enabled?() do
      %{actor: actor, address_id: id} |> new() |> Oban.insert()
    else
      {:ok, :local}
    end
  end

  def enqueue(_, _), do: {:ok, :custom}
  def enabled?, do: Application.get_env(:ritmica, :provision_dns, false)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"actor" => actor, "address_id" => id}}) do
    if enabled?(), do: provision(actor, Repo.get(SiteAddresses, id)), else: :ok
  end

  defp provision(_, nil), do: :ok

  defp provision(actor, %{kind: :subdomain} = address) do
    zone = SiteAddresses.public_domain()

    with [label, ^zone] <- String.split(address.host, ".", parts: 2),
         target when is_binary(target) and target != "" <-
           Application.get_env(:ritmica, :site_dns_target),
         {:ok, organization} <-
           Ritmica.Organizations.get_for_operator(actor, address.organization_id),
         true <- :online_booking in organization.enabled_blocks,
         {:ok, credentials} <- PlatformIntegrations.credentials("regru"),
         {:ok, %{"rrs" => records}} when is_list(records) <-
           call("get_resource_records", zone, credentials, %{}),
         :ok <- ensure_cname(records, zone, label, target, credentials),
         {:ok, verified} <- SiteAddresses.verify(actor, address.organization_id, address.id),
         true <- verified.dns == :verified and verified.https == :verified do
      case SiteAddresses.set_primary(
             actor,
             address.organization_id,
             address.id,
             {:requested, address.host}
           ) do
        {:ok, _} -> :ok
        {:error, :stale_address} -> :ok
        error -> error
      end
    else
      _ -> {:error, :dns_provisioning_pending}
    end
  end

  defp ensure_cname(records, zone, label, target, credentials) do
    case Enum.filter(records, &(&1["subname"] == label)) do
      [] ->
        with {:ok, _} <-
               call("add_cname", zone, credentials, %{subdomain: label, canonical_name: target}),
             do: :ok

      [%{"rectype" => "CNAME", "content" => content}] ->
        if String.downcase(String.trim_trailing(content, ".")) ==
             String.downcase(String.trim_trailing(target, ".")),
           do: :ok,
           else: {:error, :dns_conflict}

      _ ->
        {:error, :dns_conflict}
    end
  end

  defp call(method, zone, credentials, fields) do
    data = Map.merge(credentials, fields) |> Map.put("domains", [%{"dname" => zone}])

    http = Application.get_env(:ritmica, :reg_ru_http, Ritmica.Channels.HTTP)

    with {:ok,
          %{
            "result" => "success",
            "answer" => %{"domains" => [%{"result" => "success", "dname" => ^zone} = result]}
          }} <-
           http.post(
             "https://api.reg.ru/api/regru2/zone/" <> method,
             %{input_format: "json", output_format: "json", input_data: Jason.encode!(data)}
           ) do
      {:ok, result}
    else
      _ -> {:error, :reg_ru_unavailable}
    end
  end
end
