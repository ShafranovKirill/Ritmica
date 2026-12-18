defmodule Ritmica.Promotions do
  use Ecto.Schema
  import Ecto.Query
  import Ecto.Changeset
  alias Ritmica.LoyaltyScope
  alias Ritmica.{Access, Repo}
  alias Ritmica.Catalog.BranchScope

  schema "promotions" do
    field(:organization_id, :id)
    field(:owner_branch_id, :id)
    field(:disabled_branch_ids, {:array, :id})
    field(:branch_visible, :boolean, virtual: true, default: true)
    field(:branch_ids, {:array, :id}, default: [])
    field(:name, :string)
    field(:percent, :integer)
    field(:active, :boolean, default: true)
    timestamps(type: :utc_datetime_usec)
  end

  def preview(record, attrs),
    do: changeset(record || %__MODULE__{}, attrs)

  def changeset(record, attrs) do
    record
    |> cast(attrs, [:name, :percent, :active])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name, :percent, :active])
    |> validate_length(:name, max: 120)
    |> validate_number(:percent, greater_than: 0, less_than_or_equal_to: 100)
  end

  def list(actor, org, branch) do
    Access.run_in_block(
      actor,
      org,
      if(branch, do: :crm, else: :shared_promotions),
      :crm,
      fn member ->
        query = from(p in __MODULE__, where: p.organization_id == ^org, order_by: [p.name, p.id])

        if branch do
          with {:ok, _} <- Access.branch(member, branch),
               do: {:ok, Repo.all(LoyaltyScope.directory(query, branch))}
        else
          {:ok, Repo.all(where(query, [p], is_nil(p.owner_branch_id)))}
        end
      end
    )
  end

  def save(actor, org, branch, item, attrs, targets) do
    Access.run_in_block(
      actor,
      org,
      if(branch, do: :edit_branch, else: :shared_promotions),
      :crm,
      fn member ->
        with {:ok, ids} <- BranchScope.targets(member, branch, targets),
             {:ok, current} <- current(org, branch, item),
             :ok <-
               Repo.check_revision(
                 current,
                 if(item, do: attrs["revision"] || attrs[:revision], else: :new)
               ),
             record = current || %__MODULE__{organization_id: org, owner_branch_id: branch},
             {:ok, scoped} <-
               LoyaltyScope.prepare(
                 actor,
                 org,
                 branch,
                 changeset(record, attrs),
                 attrs,
                 if(branch, do: [], else: ids)
               ),
             {:ok, saved} <- Repo.insert_or_update(scoped),
             {:ok, _} <- LoyaltyScope.record(actor, org, branch, record, saved) do
          {:ok, saved}
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  defp current(_, _, nil), do: {:ok, nil}

  defp current(org, branch, item) do
    case Repo.get_by(from(p in __MODULE__, lock: "FOR UPDATE"), organization_id: org, id: item.id) do
      %{owner_branch_id: owner} = record when owner in [nil, branch] -> {:ok, record}
      _ -> {:error, :not_found}
    end
  end

  def best(org, branch) do
    Repo.one(
      from(p in LoyaltyScope.available(__MODULE__, branch),
        where: p.organization_id == ^org and p.active,
        order_by: [desc: p.percent, asc: p.id],
        limit: 1
      )
    )
  end
end
