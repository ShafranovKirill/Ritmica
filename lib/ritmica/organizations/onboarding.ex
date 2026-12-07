defmodule Ritmica.Organizations.Onboarding do
  @moduledoc "Resumable platform onboarding with a transactionally linked organization and owner access."

  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, EmailChallenges, Identity, Organizations, Repo}
  alias Ritmica.Organizations.{Branch, OnboardingCard, Organization}

  @fields ~w(subdomain name branch_name time_zone branch_address contact_name phone email internal_note position secondary_contact preferred_channel owner_name owner_email blocks)
  @blocks Map.new(Organization.block_keys(), &{Atom.to_string(&1), &1})

  schema "onboarding_drafts" do
    field(:step, :integer, default: 1)
    field(:data, :map, redact: true, default: %{})
    field(:revision, :integer, default: 1)
    field(:actor_id, :id)
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:invitation_id, :id)
    field(:finish_key, :string, redact: true)
    timestamps(type: :utc_datetime_usec)
  end

  def start(actor) do
    Access.run_operator(actor, fn -> Repo.insert(%__MODULE__{actor_id: actor}) end)
  end

  def get(actor, id) when is_integer(id),
    do: Access.run_operator(actor, fn -> Access.found(Repo.get(__MODULE__, id)) end)

  def active(actor) do
    Access.run_operator(actor, fn ->
      {:ok,
       Repo.all(
         from(d in __MODULE__,
           where: is_nil(d.organization_id),
           order_by: [desc: d.updated_at, desc: d.id],
           limit: 100,
           select: %{
             id: d.id,
             step: d.step,
             updated_at: d.updated_at,
             name: fragment("?->>'name'", d.data)
           }
         )
       )}
    end)
  end

  def save(actor, id, revision, step, attrs)
      when is_integer(id) and is_integer(revision) and step in 1..4 and is_map(attrs) do
    Access.run_operator(actor, fn ->
      with {:ok, draft} <- lock(id),
           :ok <- editable(draft, revision),
           true <- step <= draft.step + 1 and valid_input?(attrs),
           data = Ritmica.Customers.Phone.normalize_draft(Map.merge(draft.data, attrs)),
           :ok <- validate_steps(data, step - 1) do
        Repo.update(
          change(draft, data: data, step: step, revision: revision + 1, actor_id: actor),
          log: false
        )
      else
        false -> {:error, :invalid_draft}
        error -> error
      end
    end)
  end

  def save(_, _, _, _, _), do: {:error, :invalid_draft}

  # Advance the new wizard in screen order. Existing callers of save/5 keep
  # the validation contract of older drafts.
  def save_wizard(actor, id, revision, step, direction, attrs)
      when is_integer(id) and is_integer(revision) and step in 1..3 and
             direction in [:stay, :back, :next] and is_map(attrs) do
    Access.run_operator(actor, fn ->
      with {:ok, draft} <- lock(id),
           :ok <- editable(draft, revision),
           true <- min(draft.step, 3) == step and valid_input?(attrs),
           data = Ritmica.Customers.Phone.normalize_draft(Map.merge(draft.data, attrs)),
           :ok <- validate_wizard(data, step, direction) do
        target = %{stay: step, back: max(1, step - 1), next: min(3, step + 1)}[direction]

        Repo.update(
          change(draft, data: data, step: target, revision: revision + 1, actor_id: actor),
          log: false
        )
      else
        false -> {:error, :invalid_draft}
        error -> error
      end
    end)
  end

  def validate_wizard(data, 1, :next) do
    with :ok <- validate_name(data), do: validate_contact(data, 2)
  end

  def validate_wizard(data, 2, :next) do
    with {:ok, _} <- apply_action(Branch.changeset(%Branch{}, branch_attrs(data)), :validate),
         do: validate_owner(data, 3)
  end

  def validate_wizard(_, _, _), do: :ok

  defp validate_name(%{"name" => name}) when is_binary(name) do
    if String.trim(name) != "" and String.length(name) <= 160,
      do: :ok,
      else: {:error, {:invalid_field, :name}}
  end

  defp validate_name(_), do: {:error, {:invalid_field, :name}}

  def finish_wizard(actor, id, revision, attrs, password \\ nil) do
    Access.run_operator(actor, fn ->
      with {:ok, draft} <- lock(id) do
        if draft.organization_id do
          {:ok, result(draft)}
        else
          with {:ok, saved} <- save_wizard(actor, id, revision, 3, :stay, attrs),
               do: finish(actor, id, saved.revision, "wizard:#{id}", password)
        end
      end
    end)
  end

  def finish(actor, id, revision, key), do: finish(actor, id, revision, key, nil)

  defp finish(actor, id, revision, key, password)
       when is_integer(id) and is_integer(revision) and is_binary(key) and
              byte_size(key) in 1..120 do
    Access.run_operator(actor, fn ->
      with {:ok, draft} <- lock(id) do
        case draft do
          %{finish_key: ^key, actor_id: ^actor, revision: current} when current == revision + 1 ->
            {:ok, result(draft)}

          _ ->
            with :ok <- editable(draft, revision),
                 :ok <- validate_steps(draft.data, 3) do
              create_workspace(actor, draft, key, password)
            end
        end
      end
    end)
  end

  defp finish(_, _, _, _, _), do: {:error, :invalid_draft}

  defp create_workspace(actor, draft, key, password) do
    data = draft.data

    with {:ok, blocks} <- parse_blocks(data["blocks"]),
         {:ok, org} <-
           Organizations.create(
             actor,
             "onboarding:#{draft.id}",
             %{name: data["name"], slug: internal_slug(draft)},
             branch_attrs(data)
           ),
         %Branch{id: branch_id} <- Repo.get_by!(Branch, organization_id: org.id, default: true),
         {:ok, _} <- Organizations.put_onboarding_card(actor, org.id, contact_attrs(data)),
         {:ok, _} <- Organizations.set_blocks(actor, org.id, blocks),
         {:ok, _} <- reserve_address(actor, org.id, data, blocks),
         {:ok, invitation_id} <- setup_owner(actor, org.id, data, password),
         {:ok, finished} <-
           Repo.update(
             change(draft,
               organization_id: org.id,
               branch_id: branch_id,
               invitation_id: invitation_id,
               finish_key: key,
               actor_id: actor,
               revision: draft.revision + 1
             )
           ),
         {:ok, _} <- Audit.record(actor, org.id, "onboarding.finished", draft.id) do
      {:ok, result(finished)}
    end
  end

  defp reserve_address(actor, org, %{"subdomain" => name}, blocks) do
    if :online_booking in blocks do
      Ritmica.SiteAddresses.change_subdomain(actor, org, name)
    else
      {:ok, nil}
    end
  end

  defp reserve_address(_, _, _, _), do: {:ok, nil}

  defp setup_owner(actor, org, data, nil) do
    with {:ok, invitation} <-
           Identity.invite_first_owner(actor, org, data["owner_email"], data["owner_name"]),
         do: {:ok, invitation.id}
  end

  defp setup_owner(actor, org, data, password) do
    with {:ok, _} <-
           Identity.create_first_owner(
             actor,
             org,
             data["owner_email"],
             data["owner_name"],
             password
           ),
         do: {:ok, nil}
  end

  defp lock(id),
    do: Access.found(Repo.one(from(d in __MODULE__, where: d.id == ^id, lock: "FOR UPDATE")))

  defp editable(%{organization_id: id}, _) when not is_nil(id), do: {:error, :already_finished}
  defp editable(%{revision: revision}, revision), do: :ok
  defp editable(%{revision: current}, _), do: {:error, {:stale, current}}

  defp valid_input?(attrs) do
    Map.keys(attrs) -- @fields == [] and
      Enum.all?(attrs, fn
        {"blocks", blocks} ->
          match?({:ok, _}, parse_blocks(blocks))

        {_, nil} ->
          true

        {_, value} ->
          is_binary(value) and byte_size(value) <= 5_000 and
            String.valid?(value) and not String.contains?(value, <<0>>)
      end)
  end

  defp validate_steps(_, 0), do: :ok

  defp validate_steps(data, step) do
    with true <-
           is_binary(data["name"]) and String.trim(data["name"]) != "" and
             String.length(data["name"]) <= 160,
         {:ok, _} <- apply_action(Branch.changeset(%Branch{}, branch_attrs(data)), :validate),
         :ok <- validate_contact(data, step),
         :ok <- validate_owner(data, step) do
      :ok
    else
      false -> {:error, {:invalid_field, :name}}
      error -> error
    end
  end

  defp validate_contact(_, 1), do: :ok

  defp validate_contact(data, _) do
    with {:ok, _} <-
           apply_action(
             OnboardingCard.changeset(%OnboardingCard{}, contact_attrs(data)),
             :validate
           ),
         do: :ok
  end

  defp validate_owner(data, 3) do
    with true <- is_binary(data["owner_name"]) and String.trim(data["owner_name"]) != "",
         {:ok, _} <- EmailChallenges.normalize(data["owner_email"]),
         {:ok, _} <- parse_blocks(data["blocks"]) do
      :ok
    else
      false -> {:error, {:invalid_field, :owner_name}}
      error -> error
    end
  end

  defp validate_owner(_, _), do: :ok

  defp branch_attrs(data) do
    %{name: data["branch_name"], time_zone: data["time_zone"], address: data["branch_address"]}
  end

  defp contact_attrs(data),
    do:
      Map.take(
        data,
        ~w(contact_name phone email internal_note position secondary_contact preferred_channel)
      )

  defp internal_slug(draft),
    do:
      "studio-" <>
        Integer.to_string(draft.id) <>
        "-" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

  defp parse_blocks(nil), do: {:ok, []}

  defp parse_blocks(blocks) when is_list(blocks) and length(blocks) <= map_size(@blocks) do
    if Enum.all?(blocks, &Map.has_key?(@blocks, &1)),
      do: {:ok, Enum.map(blocks, &Map.fetch!(@blocks, &1))},
      else: {:error, {:invalid_field, :blocks}}
  end

  defp parse_blocks(_), do: {:error, {:invalid_field, :blocks}}

  defp result(draft) do
    %{
      id: draft.id,
      revision: draft.revision,
      organization_id: draft.organization_id,
      branch_id: draft.branch_id,
      invitation_id: draft.invitation_id,
      next: if("online_booking" in (draft.data["blocks"] || []), do: :address, else: :done)
    }
  end
end
