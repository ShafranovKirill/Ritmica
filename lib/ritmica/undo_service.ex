defmodule Ritmica.UndoService do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.Catalog.Service
  alias Ritmica.{Access, Audit, OrganizationStorage, Repo}
  alias Ritmica.Undo.Receipt

  @fields ~w(translations category_id name booking_visible public_description public_name_en public_name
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
           |> Service.changeset(Map.delete(attrs, "translations"))
           |> Ritmica.BookingText.restore(attrs)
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
  @doc "Run a supported edit and issue a receipt in the same transaction."
  def run(actor, organization_id, subject_id, operation)
      when is_integer(actor) and is_integer(organization_id) and
             (is_integer(subject_id) or is_nil(subject_id)) and is_function(operation, 0) do
    OrganizationStorage.for_organization(organization_id, fn context ->
      prefix = OrganizationStorage.prefix(context)
      Receipt.prune_expired(context)

      Audit.with_source(:account, actor, fn ->
        with {:ok, _} <- Access.authorize(actor, organization_id, :network_catalog, prefix),
             {:ok, before} <- snapshot(organization_id, subject_id, prefix),
             before_simple? = simple?(organization_id, before, prefix),
             {:ok, saved} <- operation.(),
             :ok <- validate_result(:service, organization_id, subject_id, saved, prefix),
             {:ok, after_data} <- snapshot(organization_id, saved.id, prefix) do
          if (is_nil(before) or before["branches"] == after_data["branches"]) and
               before_simple? and
               simple?(organization_id, after_data, prefix) do
            with {:ok, token} <-
                   Receipt.issue(
                     actor,
                     organization_id,
                     :service,
                     saved.id,
                     before,
                     after_data,
                     prefix
                   ) do
              {:ok, %{value: saved, token: token}}
            end
          else
            {:ok, %{value: saved, token: nil}}
          end
        end
      end)
    end)
  end

  defp validate_result(:service, organization_id, subject_id, %Service{} = saved, prefix) do
    if saved.organization_id == organization_id and
         (is_nil(subject_id) or saved.id == subject_id) and
         (Ecto.get_meta(saved, :prefix) || "public") == prefix,
       do: :ok,
       else: {:error, :unsupported_undo}
  end

  defp validate_result(_, _, _, _, _), do: {:error, :unsupported_undo}

  def compensate(%{organization_id: org, subject_id: id} = receipt) do
    case snapshot(org, id, Ecto.get_meta(receipt, :prefix), "FOR UPDATE") do
      {:ok, current} when current == receipt.after -> restore(receipt, current)
      {:ok, _} -> {:error, :undo_conflict}
      {:error, :not_found} -> {:error, :undo_conflict}
      error -> error
    end
  end
end
