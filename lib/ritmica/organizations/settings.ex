defmodule Ritmica.Organizations.Settings do
  @moduledoc "Locked changes to organization identity, contacts and enabled blocks."
  import Ecto.Query
  import Ecto.Changeset
  alias Ritmica.{Access, Audit, Repo, OrganizationStorage}
  alias Ritmica.Organizations.{Directory, OnboardingCard, Rename, SetupSources}

  def set_booking_english(actor, id, enabled) when is_boolean(enabled) do
    Access.run_locked(actor, id, :edit_organization, "FOR NO KEY UPDATE", fn
      %{role: :owner} ->
        with {:ok, org} <-
               Directory.booking_company!(id) |> change(booking_english: enabled) |> Repo.update(),
             {:ok, _} <- Audit.record(actor, id, "organization.updated", id),
             do: {:ok, org}

      _ ->
        {:error, :forbidden}
    end)
  end

  def update_name(actor, organization_id, attrs) do
    Access.run_locked(actor, organization_id, :edit_organization, "FOR NO KEY UPDATE", fn _ ->
      org = Directory.booking_company!(organization_id)

      with {:ok, org} <- org |> Rename.name_changeset(attrs) |> Repo.update(),
           {:ok, _} <- Audit.record(actor, organization_id, "organization.updated", org.id) do
        {:ok, org}
      end
    end)
  end

  def put_onboarding_card(actor, organization_id, attrs) do
    Access.run_operator(actor, fn ->
      with {:ok, _} <- Directory.lock_company(organization_id),
           card =
             Repo.get(OnboardingCard, organization_id) ||
               %OnboardingCard{organization_id: organization_id},
           {:ok, card} <- card |> OnboardingCard.changeset(attrs) |> Repo.insert_or_update(),
           {:ok, _} <- Audit.record(actor, organization_id, "onboarding.updated", organization_id) do
        {:ok, card}
      end
    end)
  end

  def set_blocks(actor, organization_id, blocks) when is_list(blocks) do
    change_blocks(actor, organization_id, fn ->
      with {:ok, organization} <- Directory.lock_company(organization_id),
           do: persist_blocks(actor, organization, blocks)
    end)
  end

  defp persist_blocks(actor, organization, blocks) do
    with {:ok, updated} <- save_blocks(organization, blocks),
         {:ok, _} <-
           Audit.record(actor, organization.id, "organization.blocks_updated", organization.id) do
      {:ok, {:updated, updated, organization.enabled_blocks -- updated.enabled_blocks}}
    end
  end

  defp change_blocks(actor, org, callback) do
    case with_block_scope(actor, org, callback) do
      {:ok, {:updated, updated, disabled}} ->
        if disabled != [] do
          Phoenix.PubSub.broadcast(
            Ritmica.PubSub,
            Ritmica.Workplace.blocks_topic(org),
            :workplace_access_changed
          )
        end

        {:ok, updated}

      result ->
        result
    end
  end

  def toggle_block(actor, org, key, enabled) when is_boolean(enabled) do
    change_blocks(actor, org, fn ->
      with {:ok, organization} <- Directory.lock_company(org),
           block when not is_nil(block) <-
             Enum.find(Directory.block_keys(), &(to_string(&1) == key)) do
        current = organization.enabled_blocks
        selected = if enabled, do: Enum.uniq([block | current]), else: List.delete(current, block)

        with {:ok, plan} <- block_plan(organization, selected) do
          cond do
            plan.enabled == [] and plan.disabled == [] ->
              {:ok, organization}

            plan.disabled != [] ->
              {:ok, {:confirm, Map.put(plan, :selected, selected)}}

            true ->
              persist_blocks(actor, organization, selected)
          end
        end
      else
        nil -> {:error, :invalid_block}
        error -> error
      end
    end)
  end

  def preview_blocks(actor, organization_id, blocks) when is_list(blocks) do
    with_block_scope(actor, organization_id, fn ->
      with {:ok, organization} <- Directory.lock_company(organization_id),
           do: block_plan(organization, blocks)
    end)
  end

  def set_blocks(actor, organization_id, blocks, expected)
      when is_list(blocks) and is_binary(expected) do
    change_blocks(actor, organization_id, fn ->
      with {:ok, organization} <- Directory.lock_company(organization_id),
           {:ok, plan} <- block_plan(organization, blocks),
           true <- plan.revision == expected do
        persist_blocks(actor, organization, blocks)
      else
        false -> {:error, :stale_preview}
        error -> error
      end
    end)
  end

  defp with_block_scope(actor, org, callback) do
    Access.run_operator(actor, fn -> OrganizationStorage.run(org, callback) end)
  end

  defp block_plan(organization, requested) do
    changes = cast(organization, %{enabled_blocks: requested}, [:enabled_blocks])

    if changes.valid? do
      current = Enum.sort(organization.enabled_blocks)
      selected = changes |> get_field(:enabled_blocks) |> Enum.uniq() |> Enum.sort()
      disabled = current -- selected
      org = organization.id

      obligations =
        if :payments in disabled or :online_booking in disabled do
          %{
            payments: pending_ids(SetupSources.Attempt, org),
            refunds: pending_ids(SetupSources.Refund, org),
            receipts: pending_ids(SetupSources.Receipt, org)
          }
        else
          %{}
        end

      digest =
        :crypto.hash(
          :sha256,
          :erlang.term_to_binary({org, current, selected, obligations}, [:deterministic])
        )

      {:ok,
       %{
         enabled: selected -- current,
         disabled: disabled,
         open: Map.new(obligations, fn {kind, rows} -> {kind, length(rows)} end),
         revision: Base.url_encode64(digest, padding: false)
       }}
    else
      {:error, changes}
    end
  end

  defp pending_ids(module, org) do
    Repo.all(
      from(r in module,
        where: r.organization_id == ^org and r.status in [:pending, :review],
        order_by: r.id,
        select: {r.id, r.status, r.updated_at}
      )
    )
  end

  defp save_blocks(organization, blocks) do
    changeset = cast(organization, %{enabled_blocks: blocks}, [:enabled_blocks])

    case fetch_change(changeset, :enabled_blocks) do
      {:ok, values} ->
        changeset |> put_change(:enabled_blocks, Enum.uniq(values)) |> Repo.update()

      :error ->
        Repo.update(changeset)
    end
  end
end
