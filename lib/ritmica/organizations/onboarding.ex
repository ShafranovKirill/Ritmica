defmodule Ritmica.Organizations.Onboarding do
  @moduledoc "Resumable platform onboarding with a transactionally linked organization and owner access."

  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{
    Access,
    Audit,
    EmailChallenges,
    Identity,
    OrganizationStorage,
    Organizations,
    Repo,
    SiteAddresses
  }

  alias Ritmica.Organizations.{Branch, OnboardingCard, Organization}

  @fields ~w(subdomain name branch_name time_zone branch_address contact_name phone email internal_note position secondary_contact preferred_channel owner_name owner_email blocks)
  @blocks Map.new(Organization.block_keys(), &{Atom.to_string(&1), &1})

  @schema_prefix "public"
  schema "onboarding_drafts" do
    field(:mode, Ecto.Enum, values: [:master, :pro], default: :pro)
    field(:scenario_version, :integer, default: 1)
    field(:step, :integer, default: 1)
    field(:data, :map, redact: true, default: %{})
    field(:revision, :integer, default: 1)
    field(:actor_id, :id)
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:studio_branch_id, :id)
    field(:finish_fingerprint, :binary, redact: true)
    field(:invitation_id, :id)
    field(:finish_key, :string, redact: true)
    timestamps(type: :utc_datetime_usec)
  end

  def start(actor), do: start(actor, :pro)

  def start(actor, mode) when mode in [:master, :pro] do
    Access.run_operator(actor, fn -> Repo.insert(%__MODULE__{actor_id: actor, mode: mode}) end)
  end

  def start(_, _), do: {:error, :invalid_mode}

  def get(actor, id) when is_integer(id),
    do:
      Access.run_operator(actor, fn ->
        Access.found(Repo.get_by(__MODULE__, id: id, actor_id: actor))
      end)

  def active(actor) do
    Access.run_operator(actor, fn ->
      {:ok,
       Repo.all(
         from(d in __MODULE__,
           where: d.actor_id == ^actor and is_nil(d.organization_id),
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
      with {:ok, draft} <- lock_draft(actor, id),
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
      with {:ok, draft} <- lock_draft(actor, id),
           :ok <- editable(draft, revision),
           true <- min(draft.step, 3) == step and valid_input?(attrs),
           data = Ritmica.Customers.Phone.normalize_draft(Map.merge(draft.data, attrs)),
           :ok <- validate_wizard(data, step, direction) do
        target = %{stay: step, back: max(1, step - 1), next: min(3, step + 1)}[direction]
        data = if target == 3, do: suggest_address(data), else: data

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

  def validate_wizard(%{"subdomain" => label}, 3, :next) do
    case SiteAddresses.validate_subdomain(label) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, {:subdomain, reason}}
    end
  end

  def validate_wizard(_, _, _), do: :ok

  defp validate_name(%{"name" => name}) when is_binary(name) do
    if String.trim(name) != "" and String.length(name) <= 160,
      do: :ok,
      else: {:error, {:invalid_field, :name}}
  end

  defp validate_name(_), do: {:error, {:invalid_field, :name}}

  def finish_wizard(actor, id, revision, attrs, password \\ nil) do
    finish(actor, id, revision, "wizard:#{id}", attrs, password)
  end

  def finish(actor, id, revision, key), do: finish(actor, id, revision, key, %{}, nil)

  defp finish(actor, id, revision, key, attrs, password)
       when is_integer(id) and is_integer(revision) and is_binary(key) and
              byte_size(key) in 1..120 and is_map(attrs) do
    Access.run_operator(actor, fn ->
      with {:ok, draft} <- lock_draft(actor, id),
           true <- valid_input?(attrs) do
        if draft.organization_id do
          replay_finish(draft, revision, key, attrs, password)
        else
          with :ok <- editable(draft, revision),
               data = Ritmica.Customers.Phone.normalize_draft(Map.merge(draft.data, attrs)),
               data = suggest_address(data),
               :ok <- validate_steps(data, 3),
               {:ok, data, hash} <- creation_details(data, password, draft.mode) do
            create_workspace(actor, draft, data, key, password, hash)
          end
        end
      else
        false -> {:error, :invalid_draft}
        error -> error
      end
    end)
  end

  defp finish(_, _, _, _, _, _), do: {:error, :invalid_draft}

  defp replay_finish(%{finish_key: key} = draft, revision, key, attrs, password) do
    # Older wizard completions incremented the revision twice.
    case draft.finish_fingerprint do
      nil when revision in [draft.revision - 1, draft.revision - 2] ->
        if Map.merge(draft.data, attrs) == draft.data and
             is_nil(password) != is_nil(draft.invitation_id),
           do: {:ok, result(draft)},
           else: {:error, :idempotency_conflict}

      hash when revision == draft.revision - 1 ->
        data = Ritmica.Customers.Phone.normalize_draft(Map.merge(draft.data, attrs))

        case creation_details(data, password, draft.mode) do
          {:ok, _, ^hash} -> {:ok, result(draft)}
          _ -> {:error, :idempotency_conflict}
        end

      _ ->
        {:error, :already_finished}
    end
  end

  defp replay_finish(_, _, _, _, _), do: {:error, :already_finished}

  defp suggest_address(%{"subdomain" => label} = data) when is_binary(label), do: data

  defp suggest_address(data),
    do: Map.put(data, "subdomain", SiteAddresses.suggest_subdomain(data["name"]))

  defp creation_details(data, password, mode) do
    with {:ok, host} <- SiteAddresses.subdomain_host(data["subdomain"]),
         {:ok, email} <- EmailChallenges.normalize(data["owner_email"]) do
      data =
        data
        |> Map.put("subdomain", hd(String.split(host, ".", parts: 2)))
        |> Map.put("blocks", (data["blocks"] || []) |> Enum.uniq() |> Enum.sort())
        |> Map.put("owner_email", email)

      method = if is_nil(password), do: :invitation, else: :password

      {:ok, data,
       Organizations.fingerprint(
         if mode == :pro, do: {host, data, method}, else: {host, data, method, mode}
       )}
    end
  end

  defp create_workspace(actor, draft, data, key, password, hash) do
    with {:ok, blocks} <- parse_blocks(data["blocks"]),
         {:ok, org} <-
           Organizations.create(
             actor,
             "onboarding:#{draft.id}",
             %{
               mode: draft.mode,
               name: data["name"],
               slug: internal_slug(draft),
               subdomain: data["subdomain"]
             },
             branch_attrs(data)
           ),
         %Branch{id: branch_id} <-
           Repo.get_by!(Branch, [organization_id: org.id, default: true],
             prefix: OrganizationStorage.studio_prefix(org.id)
           ),
         {:ok, _} <- Organizations.put_onboarding_card(actor, org.id, contact_attrs(data)),
         {:ok, _} <- Organizations.set_blocks(actor, org.id, blocks),
         {:ok, invitation_id} <- setup_owner(actor, org.id, data, password),
         {:ok, finished} <-
           Repo.update(
             change(draft,
               data: data,
               organization_id: org.id,
               studio_branch_id: branch_id,
               invitation_id: invitation_id,
               finish_key: key,
               finish_fingerprint: hash,
               revision: draft.revision + 1
             ),
             log: false
           ),
         {:ok, _} <- Audit.record(actor, org.id, "onboarding.finished", draft.id) do
      {:ok, result(finished)}
    end
  end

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

  defp lock_draft(actor, id),
    do:
      Access.found(
        Repo.one(
          from(d in __MODULE__, where: d.id == ^id and d.actor_id == ^actor, lock: "FOR UPDATE")
        )
      )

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
      branch_id: draft.studio_branch_id || draft.branch_id,
      host: (address = SiteAddresses.permanent(draft.organization_id)) && address.host,
      invitation_id: draft.invitation_id,
      next: if("online_booking" in (draft.data["blocks"] || []), do: :address, else: :done)
    }
  end
end
