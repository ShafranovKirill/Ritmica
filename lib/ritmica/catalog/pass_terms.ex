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
    |> then(&Ritmica.Catalog.ServicePassTypes.attach_types(org, &1))
    |> Map.new(fn s ->
      {s.id,
       %{
         allowed:
           not s.active_pass_only and (is_nil(s.payment_modes) or "pass" in s.payment_modes),
         types: s.pass_type_ids
       }}
    end)
  end
end
