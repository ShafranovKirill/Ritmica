defmodule Ritmica.UndoService do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.Catalog.Service
  alias Ritmica.Repo

  @fields ~w(category_id name public_description public_name_en public_name
    public_description_html price_min_minor price_max_minor service_type capacity
    trial_enabled trial_price_minor prepayment_required pass_required auto_redeem
    receipt_name reminder_interval photo_data duration_minutes buffer_before_minutes
    buffer_after_minutes owner_branch_id)

  # Every direct service consumer must be absent. service_branches are owned links and
  # are captured separately; all other links make the save ineligible for a receipt.
  @consumers ~w(offerings notes class_series class_sessions bookings wait_entries
    payment_policies visit_passes customer_discounts booking_reservations)

  def snapshot(org, id, prefix, lock \\ "FOR NO KEY UPDATE")

  def snapshot(_org, nil, _prefix, _lock), do: {:ok, nil}

  def snapshot(org, id, prefix, lock) do
    case Repo.one(service_query(org, id, lock), prefix: prefix) do
      nil ->
        {:error, :not_found}

      service ->
        with :ok <- lock_links(lock, prefix) do
          branches =
            Repo.all(
              from(a in "service_branches",
                where: a.organization_id == ^org and a.service_id == ^id,
                order_by: a.branch_id,
                select: %{"branch_id" => a.branch_id, "active" => a.active}
              ),
              prefix: prefix
            )

          data =
            Map.take(service, Enum.map(@fields, &String.to_existing_atom/1))
            |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
            |> Map.put("id", service.id)
            |> Map.put("revision", Repo.revision(service))

          {:ok, %{"service" => data, "branches" => branches}}
        end
    end
  end

  defp service_query(org, id, "FOR UPDATE") do
    from(s in Service,
      where: s.organization_id == ^org and s.id == ^id,
      select_merge: %{photo_data: s.photo_data},
      lock: "FOR UPDATE"
    )
  end

  defp service_query(org, id, _) do
    from(s in Service,
      where: s.organization_id == ^org and s.id == ^id,
      select_merge: %{photo_data: s.photo_data},
      lock: "FOR NO KEY UPDATE"
    )
  end

  def simple?(_org, nil, _prefix), do: true

  def simple?(
        org,
        %{"service" => %{"owner_branch_id" => nil, "prepayment_required" => false}} = data,
        prefix
      ) do
    id = service_id(data)

    Enum.all?(@consumers, fn table ->
      not Repo.exists?(
        from(row in table, where: row.organization_id == ^org and row.service_id == ^id),
        prefix: prefix
      )
    end) and not soft_referenced?(org, id, prefix)
  end

  def simple?(_, _, _), do: false

  def restore(%{before: nil, organization_id: org, subject_id: id} = receipt, current) do
    prefix = Ecto.get_meta(receipt, :prefix)

    with :ok <- lock_soft_references(prefix),
         true <- simple?(org, current, prefix),
         false <- space_linked?(org, id, prefix) do
      Repo.delete_all(
        from(a in "service_branches", where: a.organization_id == ^org and a.service_id == ^id),
        prefix: prefix
      )

      case Repo.get_by(Service, [organization_id: org, id: id], prefix: prefix)
           |> Repo.delete() do
        {:error, _} -> {:error, :undo_has_dependencies}
        result -> result
      end
    else
      dependency when is_boolean(dependency) -> {:error, :undo_has_dependencies}
      error -> error
    end
  end

  def restore(%{before: before, organization_id: org, subject_id: id} = receipt, current) do
    prefix = Ecto.get_meta(receipt, :prefix)

    with :ok <- lock_soft_references(prefix),
         true <- simple?(org, current, prefix) do
      attrs = Map.take(before["service"], @fields)

      service =
        Repo.one!(
          from(s in Service,
            where: s.organization_id == ^org and s.id == ^id,
            select_merge: %{photo_data: s.photo_data}
          ),
          prefix: prefix
        )

      case service
           |> Service.changeset(attrs)
           |> Repo.update() do
        {:error, _} -> {:error, :undo_conflict}
        result -> result
      end
    else
      false -> {:error, :undo_has_dependencies}
      error -> error
    end
  end

  defp space_linked?(org, id, prefix) do
    Repo.exists?(
      from(s in "branch_space_services",
        where: s.organization_id == ^org and s.service_id == ^id
      ),
      prefix: prefix
    )
  end

  defp soft_referenced?(org, id, prefix) do
    Enum.any?(
      [
        {"benefit_types", "terms"},
        {"gift_certificates", "policy"},
        {"publications", "draft"},
        {"publication_versions", "content"}
      ],
      fn {table, column} ->
        query =
          "SELECT EXISTS (SELECT 1 FROM #{prefix}.#{table} WHERE organization_id = $1 AND (" <>
            "jsonb_path_exists(#{column}, '$.**.service_id ? (@ == $id)', jsonb_build_object('id', $2::bigint)) OR " <>
            "jsonb_path_exists(#{column}, '$.**.service_ids[*] ? (@ == $id)', jsonb_build_object('id', $2::bigint))))"

        {:ok, %{rows: [[found?]]}} = Repo.query(query, [org, id])
        found?
      end
    )
  end

  defp lock_soft_references(prefix) do
    tables =
      Enum.map_join(
        ~w(benefit_types gift_certificates publications publication_versions),
        ", ",
        &"#{prefix}.#{&1}"
      )

    case Repo.query("LOCK TABLE #{tables} IN SHARE MODE") do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp service_id(%{"service" => data}) do
    # The receipt's subject ID is supplied by the caller; this is only used by
    # eligibility checks on the snapshots.
    data["id"]
  end

  defp lock_links("FOR UPDATE", prefix) do
    case Repo.query("LOCK TABLE #{prefix}.service_branches IN SHARE ROW EXCLUSIVE MODE") do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp lock_links(_, _), do: :ok
end
