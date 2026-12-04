defmodule Ritmica.Audit do
  @moduledoc "Server-generated audit events. Only identifiers and action names are stored."
  use Ecto.Schema
  import Ecto.Query

  alias Ritmica.{Access, Repo}

  schema "audit_events" do
    field(:organization_id, :id)
    field(:actor_id, :id)
    field(:action, :string)
    field(:subject_id, :id)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  @doc false
  def record(actor_id, organization_id, action, subject_id \\ nil) do
    Repo.insert(%__MODULE__{
      actor_id: actor_id,
      organization_id: organization_id,
      action: action,
      subject_id: subject_id
    })
  end

  def list_for_organization(actor, organization_id) do
    Access.run(actor, organization_id, :manage, fn _ ->
      {:ok,
       Repo.all(
         from(event in __MODULE__,
           where: event.organization_id == ^organization_id,
           order_by: event.id
         )
       )}
    end)
  end

  def list_for_platform(actor) do
    Access.run_operator(actor, fn ->
      {:ok, Repo.all(from(event in __MODULE__, order_by: event.id))}
    end)
  end
end
