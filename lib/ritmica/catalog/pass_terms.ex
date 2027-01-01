defmodule Ritmica.Catalog.PassTerms do
  @moduledoc "Service eligibility for issuing and applying passes."
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Catalog.{Service, ServiceRead}

  def exists?(org, id),
    do: Repo.exists?(from(s in Service, where: s.organization_id == ^org and s.id == ^id))

  def for_services(org, ids) do
    from(s in Service, where: s.organization_id == ^org and s.id in ^ids)
    |> ServiceRead.with_terms()
    |> Repo.all()
    |> then(&attach_types(org, &1))
    |> Map.new(fn s ->
      {s.id,
       %{
         allowed:
           not s.active_pass_only and (is_nil(s.payment_modes) or "pass" in s.payment_modes),
         types: s.pass_type_ids
       }}
    end)
  end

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
