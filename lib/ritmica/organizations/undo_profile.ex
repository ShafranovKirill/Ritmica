defmodule Ritmica.Organizations.UndoProfile do
  @moduledoc "Compare and restore company names and locations inside the receipt transaction."
  import Ecto.Query
  alias Ritmica.{OrganizationStorage, Repo}
  alias Ritmica.Organizations.{Branch, Organization}
  @subjects %{branch: Branch, operator_branch: Branch}
  def validate_result(kind, organization_id, subject_id, %{__struct__: type} = saved, prefix)
      when :erlang.map_get(kind, @subjects) == type do
    if saved.organization_id == organization_id and
         (is_nil(subject_id) or saved.id == subject_id) and
         (Ecto.get_meta(saved, :prefix) || "public") == prefix,
       do: :ok,
       else: {:error, :unsupported_undo}
  end

  def validate_result(:organization_name, org, org, %Organization{id: org}, _), do: :ok

  def validate_result(_, _, _, _, _), do: {:error, :unsupported_undo}
  def snapshot(:operator_branch, org, id, prefix), do: snapshot(:branch, org, id, prefix)

  def snapshot(:branch, organization_id, id, prefix) do
    case Repo.one(
           from(b in Branch,
             where: b.id == ^id and b.organization_id == ^organization_id,
             select_merge: %{
               instagram_url: b.instagram_url,
               vk_url: b.vk_url,
               telegram_url: b.telegram_url,
               yandex_url: b.yandex_url,
               logo_data: b.logo_data,
               description: b.description,
               translations: b.translations,
               opening_hours: fragment("to_jsonb(?) -> 'opening_hours'", b)
             },
             lock: "FOR NO KEY UPDATE"
           ),
           prefix: prefix
         ) do
      nil ->
        {:error, :not_found}

      branch ->
        {:ok,
         Map.put(
           branch_data(branch),
           "path",
           Ritmica.SiteAddresses.locked_branch_path(organization_id, id)
         )}
    end
  end

  def snapshot(:organization_name, org, org, _) do
    case Repo.one(
           from(o in Organization,
             where: o.id == ^org,
             select_merge: %{translations: o.translations},
             lock: "FOR NO KEY UPDATE"
           )
         ) do
      nil ->
        {:error, :not_found}

      organization ->
        {:ok,
         %{
           "name" => organization.name,
           "translations" => organization.translations,
           "revision" => Repo.revision(organization)
         }}
    end
  end

  def snapshot(_, _, _, _), do: {:error, :unsupported_undo}

  defp branch_data(branch) do
    Map.take(branch, [
      :id,
      :name,
      :address,
      :instagram_url,
      :vk_url,
      :telegram_url,
      :yandex_url,
      :phone,
      :time_zone,
      :logo_data,
      :description,
      :translations,
      :default,
      :opening_hours,
      :booking_step_minutes,
      :booking_horizon_days,
      :booking_notice_minutes,
      :cancellation_notice_minutes
    ])
    |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
    |> Map.put("revision", Repo.revision(branch))
  end

  def compensate(receipt) do
    with {:ok, current} <- locked_snapshot(receipt),
         :ok <- same?(current, receipt.after),
         do: restore(receipt, current)
  end

  defp locked_snapshot(%{kind: kind, organization_id: org, subject_id: id} = receipt)
       when kind in ["branch", "operator_branch"] do
    case Repo.one(
           from(b in Branch,
             where: b.id == ^id and b.organization_id == ^org,
             lock: "FOR UPDATE",
             select_merge: %{
               instagram_url: b.instagram_url,
               vk_url: b.vk_url,
               telegram_url: b.telegram_url,
               yandex_url: b.yandex_url,
               logo_data: b.logo_data,
               description: b.description,
               translations: b.translations,
               opening_hours: fragment("to_jsonb(?) -> 'opening_hours'", b)
             }
           ),
           prefix: Ecto.get_meta(receipt, :prefix)
         ) do
      nil -> {:error, :undo_conflict}
      branch -> {:ok, branch}
    end
  end

  defp locked_snapshot(%{kind: "organization_name", organization_id: org, subject_id: org}) do
    case Repo.one(
           from(o in Organization,
             where: o.id == ^org,
             select_merge: %{translations: o.translations},
             lock: "FOR UPDATE"
           )
         ) do
      nil -> {:error, :undo_conflict}
      organization -> {:ok, organization}
    end
  end

  defp same?(%Branch{} = current, expected) do
    actual = branch_data(current)

    actual =
      if Map.has_key?(expected, "path") do
        Map.put(
          actual,
          "path",
          Ritmica.SiteAddresses.locked_branch_path(current.organization_id, current.id)
        )
      else
        actual
      end

    compare_data(actual, Map.put_new(expected, "opening_hours", nil))
  end

  defp same?(%Organization{} = current, expected),
    do:
      compare_data(
        %{
          "name" => current.name,
          "translations" => current.translations,
          "revision" => Repo.revision(current)
        },
        expected
      )

  defp compare_data(actual, expected) do
    if actual == expected, do: :ok, else: {:error, :undo_conflict}
  end

  defp restore(%{kind: "organization_name", before: before}, %Organization{} = organization) do
    organization
    |> Ritmica.Organizations.Rename.name_changeset(%{name: before["name"]})
    |> Ritmica.BookingText.restore(before)
    |> Repo.update()
  end

  defp restore(%{kind: kind, before: nil}, %Branch{} = branch)
       when kind in ["branch", "operator_branch"] do
    prefix = Ecto.get_meta(branch, :prefix)

    with false <- branch.default,
         false <-
           Repo.exists?(from(p in branch_paths(branch), where: not is_nil(p.first_published_at))),
         :ok <- lock_soft_reference_tables(prefix),
         false <-
           Repo.exists?(
             from(h in "online_booking_hours", where: field(h, :branch_id) == ^branch.id),
             prefix: prefix
           ),
         false <- branch_in_array?(branch),
         {:ok, deleted} <- delete_unreferenced_branch(branch),
         {:ok, :released} <-
           OrganizationStorage.run(branch.organization_id, fn ->
             with :ok <-
                    Ritmica.SiteAddresses.delete_unpublished_branch_path(
                      branch.organization_id,
                      branch.id
                    ),
                  do: {:ok, :released}
           end) do
      {:ok, deleted}
    else
      true -> {:error, :undo_has_dependencies}
      error -> error
    end
  end

  defp restore(%{kind: kind, before: before, after: after_data}, %Branch{} = branch)
       when kind in ["branch", "operator_branch"] do
    changes =
      before
      |> Map.take(
        ~w(name address phone instagram_url vk_url telegram_url yandex_url time_zone logo_data description opening_hours booking_step_minutes booking_horizon_days booking_notice_minutes cancellation_notice_minutes)
      )

    with :ok <- restore_branch_path(branch, before["path"], after_data["path"]),
         {:ok, restored} <-
           branch
           |> Branch.changeset(changes)
           |> Ritmica.BookingText.restore(before)
           |> Repo.update() do
      if branch.time_zone != restored.time_zone or branch.opening_hours != restored.opening_hours,
        do: {:ok, {:calendar_changed, restored}},
        else: {:ok, restored}
    end
  end

  defp restore_branch_path(_, path, path), do: :ok

  defp restore_branch_path(branch, previous, expected) do
    case Ritmica.SiteAddresses.update_branch_path(
           branch.organization_id,
           branch.id,
           previous,
           expected
         ) do
      {:ok, _} -> :ok
      _ -> {:error, :undo_conflict}
    end
  end

  defp branch_paths(branch) do
    from(p in "organization_branch_paths",
      prefix: "platform",
      where: p.organization_id == ^branch.organization_id and p.branch_id == ^branch.id
    )
  end

  # These tables hold branch identifiers outside foreign keys. A SHARE lock serializes
  # their current writes with the dependency check and deletion in this transaction.
  defp lock_soft_reference_tables(prefix) do
    tables =
      Enum.map_join(
        ~w(benefit_types bookings gift_certificates promotions publications publication_versions service_categories visit_passes online_booking_hours),
        ", ",
        &"#{prefix}.#{&1}"
      )

    case Repo.query("LOCK TABLE #{tables} IN SHARE MODE") do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp branch_in_array?(branch) do
    Enum.any?(~w(service_categories visit_passes benefit_types promotions), fn table ->
      Repo.exists?(
        from(row in table,
          where:
            field(row, :organization_id) == ^branch.organization_id and
              ^branch.id in field(row, :branch_ids)
        ),
        prefix: Ecto.get_meta(branch, :prefix)
      )
    end) or
      Enum.any?(~w(benefit_types promotions), fn table ->
        Repo.exists?(
          from(row in table,
            where:
              field(row, :organization_id) == ^branch.organization_id and
                ^branch.id in field(row, :disabled_branch_ids)
          ),
          prefix: Ecto.get_meta(branch, :prefix)
        )
      end) or branch_in_json?(branch)
  end

  defp branch_in_json?(branch) do
    Enum.any?(
      [
        {"publications", "draft"},
        {"publication_versions", "content"},
        {"gift_certificates", "policy"},
        {"bookings", "terms"}
      ],
      fn {table, column} ->
        query =
          "SELECT EXISTS (SELECT 1 FROM #{Ecto.get_meta(branch, :prefix)}.#{table} WHERE organization_id = $1 AND COALESCE(#{column}->'branch_ids', '[]'::jsonb) @> jsonb_build_array($2::bigint))"

        {:ok, %{rows: [[found?]]}} = Repo.query(query, [branch.organization_id, branch.id])
        found?
      end
    )
  end

  defp delete_unreferenced_branch(branch) do
    constraints = ~w(
      invitation_branches_branch_id_fkey membership_branches_branch_id_fkey
      performer_branches_branch_id_fkey customers_branch_id_fkey notes_branch_id_fkey
      class_series_branch_id_fkey bookings_branch_id_fkey wait_entries_branch_id_fkey
      gift_certificates_account_branch_id_fkey shift_cancellations_branch_id_fkey
      payroll_statements_branch_id_fkey data_exchange_files_branch_id_fkey
      onboarding_drafts_branch_id_fkey services_owner_branch_id_fkey
      service_branches_branch_id_fkey audit_events_branch_id_fkey
      service_categories_owner_branch_id_fkey benefit_types_owner_branch_id_fkey
      promotions_owner_branch_id_fkey booking_series_templates_branch_id_fkey
      booking_reservations_branch_id_fkey
    )

    changeset =
      Enum.reduce(constraints, Ecto.Changeset.change(branch), fn name, changeset ->
        Ecto.Changeset.foreign_key_constraint(changeset, :id, name: name)
      end)

    case Repo.delete(changeset) do
      {:error, %Ecto.Changeset{}} -> {:error, :undo_has_dependencies}
      result -> result
    end
  end
end
