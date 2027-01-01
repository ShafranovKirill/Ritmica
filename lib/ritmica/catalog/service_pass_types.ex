defmodule Ritmica.Catalog.ServicePassTypes do
  @moduledoc "Bulk service terms shared by the editor and pass eligibility checks."
  import Ecto.Query
  alias Ritmica.Repo

  def attach_types(org, services) do
    ids =
      for s <- services,
          s.organization_id == org,
          s.active_pass_only || "pass" in (s.payment_modes || []),
          do: s.id

    types =
      case ids do
        [] ->
          %{}

        _ ->
          from(t in "service_pass_types",
            where: t.organization_id == ^org and t.service_id in ^ids,
            order_by: [t.service_id, t.benefit_type_id],
            select: {t.service_id, t.benefit_type_id}
          )
          |> Repo.all(
            prefix: Repo.organization_prefix() || Ecto.get_meta(hd(services), :prefix) || "public"
          )
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      end

    if Ritmica.RelationRead.enabled?(:m) do
      groups =
        Map.new(ids, fn id ->
          {{:service, id}, Enum.map(Map.get(types, id, []), &{:benefit_type, &1})}
        end)

      :ok =
        Ritmica.RelationRead.groups(
          Ritmica.Catalog.RelationDirectory,
          {:catalog, :service_pass_types},
          groups
        )
    end

    Enum.map(services, fn %{organization_id: ^org} = s ->
      %{s | pass_type_ids: Map.get(types, s.id, [])}
    end)
  end
end
