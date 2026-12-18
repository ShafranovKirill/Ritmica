defmodule Ritmica.CRM.Segments do
  @moduledoc "Saved segment rules and atomically replaced customer memberships."
  import Ecto.Query
  import Ecto.Changeset
  alias Ritmica.{Access, CRM, Customers, Repo}
  alias Ritmica.CRM.Segment

  def create(actor, org, name, description, criteria, activate) do
    Access.run_in_block(actor, org, :manage, :crm, fn member ->
      with {:ok, saved} <-
             write(
               member,
               %Segment{organization_id: org, enabled: false},
               name,
               description,
               criteria
             ) do
        if activate, do: apply_action(member, saved, :enable), else: {:ok, saved}
      end
    end)
  end

  defp write(member, segment, name, description, criteria) do
    with true <- Ritmica.TextValidation.valid_text?(name, 100) and map_size(criteria) > 0,
         {:ok, _} <- CRM.Audience.audience(member, criteria) do
      segment
      |> change(
        name: String.trim(name),
        description: String.trim(description),
        criteria: criteria,
        calculated_at: nil
      )
      |> validate_length(:description, max: 1000)
      |> unique_constraint(:name, name: :customer_segments_organization_id_name_index)
      |> Repo.insert_or_update()
    else
      false -> {:error, :invalid_criteria}
      error -> error
    end
  end

  def update(actor, org, id, action) do
    Access.run_in_block(actor, org, :manage, :crm, fn member ->
      with {:ok, segment} <-
             Access.found(
               Repo.one(
                 from(s in Segment,
                   where: s.organization_id == ^org and s.id == ^id,
                   lock: "FOR UPDATE"
                 )
               )
             ) do
        apply_action(member, segment, action)
      end
    end)
  end

  defp apply_action(member, segment, {:edit, name, description, criteria}) do
    with {:ok, saved} <- write(member, segment, name, description, criteria) do
      if saved.enabled, do: apply_action(member, saved, :refresh), else: {:ok, saved}
    end
  end

  defp apply_action(_, segment, :disable), do: Repo.update(change(segment, enabled: false))
  defp apply_action(_, %{enabled: false}, :refresh), do: {:error, :disabled}

  defp apply_action(member, segment, action) when action in [:enable, :refresh] do
    with {:ok, query} <- CRM.Audience.audience(member, segment.criteria) do
      org = segment.organization_id
      id = segment.id

      Repo.delete_all(
        from(m in "segment_members", where: m.organization_id == ^org and m.segment_id == ^id)
      )

      rows =
        from(c in exclude(query, :order_by),
          select: %{
            organization_id: c.organization_id,
            segment_id: type(^id, :id),
            customer_id: c.id
          }
        )

      Repo.insert_all("segment_members", rows)
      Repo.update(change(segment, enabled: true, calculated_at: DateTime.utc_now()))
    end
  end

  # Existing saved searches continue working until their first scheduled refresh.
  def members(_, %{enabled: true, calculated_at: nil}, query), do: query

  def members(member, segment, _) do
    from(c in Customers.scoped_customers(member),
      join: m in "segment_members",
      on: m.organization_id == c.organization_id and m.customer_id == c.id,
      where: m.segment_id == ^segment.id and ^segment.enabled,
      order_by: c.id
    )
  end
end
