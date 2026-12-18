defmodule Ritmica.Catalog.PassTerms do
  @moduledoc "Service eligibility for issuing and applying passes."
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Catalog.Service

  def exists?(org, id),
    do: Repo.exists?(from(s in Service, where: s.organization_id == ^org and s.id == ^id))

  def for_services(org, ids) do
    from(s in Service, where: s.organization_id == ^org and s.id in ^ids)
    |> Service.with_terms()
    |> Repo.all()
    |> Map.new(fn s ->
      {s.id,
       %{
         allowed:
           not s.active_pass_only and (is_nil(s.payment_modes) or "pass" in s.payment_modes),
         types: Service.allowed_pass_types(s)
       }}
    end)
  end
end
