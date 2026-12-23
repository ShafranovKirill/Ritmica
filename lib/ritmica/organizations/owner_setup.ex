defmodule Ritmica.Organizations.OwnerSetup do
  @moduledoc "First-login setup for a workspace provisioned by a platform operator."
  use Ecto.Schema
  import Ecto.Query
  import Ecto.Changeset
  alias Ritmica.{Access, Audit, Catalog, EmailChallenges, Identity, Repo}
  alias Ritmica.Organizations.{Directory, SetupSources}

  @schema_prefix "public"
  @primary_key {:organization_id, :id, autogenerate: false}
  schema "organization_profiles" do
    field(:name, :string)
    field(:country, :string)
    field(:owner_kind, :string)
    field(:director_last_name, :string, redact: true)
    field(:director_first_name, :string, redact: true)
    field(:director_patronymic, :string, redact: true)
    field(:director, :string, redact: true)
    field(:email, :string, redact: true)
    field(:phone, :string, redact: true)
    field(:tax_id, :string, redact: true)
    field(:logo_url, :string)
    field(:counterparty_id, :id)
    field(:setup_owner_id, :id)
    field(:setup_step, Ecto.Enum, values: [:profile, :complete])
    field(:setup_revision, :integer)
    field(:setup_fingerprint, :binary, redact: true)
  end

  @director_fields ~w(director_last_name director_first_name director_patronymic)a

  def director_names(profile) do
    names = Map.take(profile, @director_fields)

    if Enum.all?(names, fn {_, value} -> is_nil(value) end) do
      parts = String.split(profile.director || "", ~r/\s+/u, parts: 3, trim: true)
      Map.merge(names, Map.new(Enum.zip(@director_fields, parts)))
    else
      names
    end
  end

  defdelegate managed?(org), to: Directory

  def provision(actor, key, %{"mode" => mode} = attrs, password)
      when mode in ["master", "pro"] and is_binary(key) and byte_size(key) in 1..120 and
             is_map(attrs) and is_binary(password) do
    Access.run_operator(actor, fn ->
      with {:ok, {email, owner_name, existing}} <- provision_contact(attrs),
           slug =
             "studio-" <>
               (Directory.fingerprint({actor, key})
                |> Base.encode16(case: :lower)
                |> binary_part(0, 20)),
           owner_details =
             if(attrs["owner_name"] || existing, do: {email, owner_name}, else: email),
           {:ok, org} <-
             Ritmica.Organizations.Creation.provision_empty(
               actor,
               key,
               %{name: attrs["name"], slug: slug, mode: mode},
               owner_details
             ),
           profile =
             Repo.one!(
               from(p in __MODULE__, where: p.organization_id == ^org.id, lock: "FOR UPDATE")
             ) do
        if profile.setup_owner_id do
          {:ok, org.id}
        else
          with {:ok, member} <-
                 provision_access(actor, org.id, existing, email, owner_name, password),
               {:ok, :initialized} <- Ritmica.Scheduling.initialize_schedule(org.id),
               {:ok, _} <-
                 Repo.update(
                   change(profile,
                     setup_owner_id: member.account_id,
                     counterparty_id: member.account_id,
                     setup_step: :profile,
                     setup_revision: 2
                   )
                 ),
               do: {:ok, org.id}
        end
      end
    end)
  end

  def provision(_, _, _, _), do: {:error, {:invalid_field, :mode}}

  defp provision_contact(%{"counterparty" => id}) when is_binary(id) and byte_size(id) in 1..19 do
    with {id, ""} <- Integer.parse(id),
         %Ritmica.Counterparties{} <- Repo.get(Ritmica.Counterparties, id),
         %{address: email} <- Repo.get(SetupSources.Credential, id) do
      {:ok, {email, Identity.account_name(id), id}}
    else
      _ -> {:error, :not_found}
    end
  end

  defp provision_contact(%{"counterparty" => id}) when id not in [nil, ""],
    do: {:error, :not_found}

  defp provision_contact(attrs) do
    with {:ok, email} <- EmailChallenges.normalize(attrs["email"]),
         do: {:ok, {email, attrs["owner_name"] || attrs["name"], nil}}
  end

  defp provision_access(actor, org, nil, email, name, password),
    do: Identity.create_first_owner(actor, org, email, name, password)

  defp provision_access(actor, org, id, _, _, _),
    do: Ritmica.Counterparties.assign_owner(actor, org, id)

  def operator_details(actor, org) do
    Access.run_operator(actor, fn ->
      Ritmica.OrganizationStorage.run(org, fn ->
        with %__MODULE__{} = profile <- Repo.get(__MODULE__, org),
             business <- Directory.company!(org) do
          owners =
            Repo.all(
              from(m in SetupSources.Membership,
                join: a in SetupSources.Account,
                on: a.id == m.account_id,
                left_join: c in SetupSources.Credential,
                on: c.account_id == a.id,
                where: m.organization_id == ^org and m.role == :owner and is_nil(m.revoked_at),
                order_by: a.id,
                select: %{id: a.id, name: a.name, email: c.address}
              )
            )

          next = if profile.setup_owner_id, do: progress_for(profile, business).next
          {:ok, %{profile: profile, owners: owners, next: next}}
        else
          _ -> {:error, :not_found}
        end
      end)
    end)
  end

  def operator_save(actor, org, revision, attrs) do
    attrs =
      Map.take(
        attrs,
        ~w(name email phone logo_data time_zone previous_zone instagram_url vk_url telegram_url yandex_url)
      )

    operator_change(actor, org, fn p, business ->
      cond do
        revision != p.setup_revision ->
          {:error, {:stale, p.setup_revision}}

        p.setup_step == :profile ->
          finish(p.setup_owner_id, org, revision, attrs)

        true ->
          with {:ok, saved} <-
                 p
                 |> profile_changeset(attrs)
                 |> put_change(:setup_revision, revision + 1)
                 |> Repo.update(),
               {:ok, _} <-
                 business
                 |> Ritmica.Organizations.Rename.name_changeset(%{name: saved.name})
                 |> Repo.update(),
               :ok <- save_master_settings(business, p, attrs),
               do: {:ok, saved}
      end
    end)
  end

  defp save_master_settings(
         %{mode: :master, id: org},
         %{setup_step: :complete},
         %{"time_zone" => _} = attrs
       ) do
    branch =
      Directory.lock_default(org)

    with %{} <- branch,
         true <- attrs["previous_zone"] == branch.time_zone,
         changes =
           Directory.change_branch(
             branch,
             Map.take(attrs, ~w(time_zone instagram_url vk_url telegram_url yandex_url))
           ),
         {:ok, saved} <- Repo.update(changes) do
      if changed?(changes, :time_zone),
        do: Ritmica.Scheduling.invalidate_branch(saved),
        else: :ok
    else
      false -> {:error, :stale_revision}
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp save_master_settings(_, _, _), do: :ok

  defp operator_change(actor, org, fun) do
    Access.run_operator(actor, fn ->
      Ritmica.OrganizationStorage.run(org, fn ->
        with {:ok, business} <- Directory.lock_company(org),
             %__MODULE__{} = p <-
               Repo.one(
                 from(p in __MODULE__, where: p.organization_id == ^org, lock: "FOR UPDATE")
               ),
             {:ok, saved} <- fun.(p, business),
             {:ok, _} <- Audit.record(actor, org, "operator.business_settings_updated", org),
             do: {:ok, saved}
      end)
    end)
  end

  def get(actor, org), do: with_owner(actor, org, fn profile -> {:ok, profile} end)

  def update_profile(actor, org, revision, attrs) do
    Access.run_locked(actor, org, :manage, "FOR NO KEY UPDATE", fn member ->
      with true <- member.role == :owner,
           %__MODULE__{} = p <- Repo.get(__MODULE__, org, prefix: "public") do
        cond do
          p.setup_revision != revision ->
            {:error, {:stale, p.setup_revision}}

          p.setup_step == :profile ->
            {:error, :setup_incomplete}

          true ->
            with {:ok, saved} <-
                   p
                   |> profile_changeset(attrs)
                   |> put_change(:setup_revision, revision + 1)
                   |> Repo.update(),
                 {:ok, _} <-
                   Ritmica.Organizations.Settings.update_name(actor, org, %{name: saved.name}),
                 {:ok, _} <- Audit.record(actor, org, "organization.profile_updated", org),
                 do: {:ok, saved}
        end
      else
        _ -> {:error, :forbidden}
      end
    end)
  end

  def journal_action(
        %Access{role: :owner, account_id: actor, organization_id: org} = member,
        company,
        catalog_ready
      ) do
    with true <- Ritmica.Permissions.available?(member, :manage),
         %__MODULE__{} = profile <-
           Repo.one(
             from(p in __MODULE__,
               where: p.organization_id == ^org and p.setup_owner_id == ^actor,
               select: struct(p, [:setup_step])
             )
           ) do
      progress_for(profile, company, %{
        branch: true,
        catalog: catalog_ready,
        primary: company
      }).next
    else
      _ -> nil
    end
  end

  def journal_action(_, _, _), do: nil

  def progress(actor, org) do
    with_owner(actor, org, fn profile ->
      business = Directory.company!(org)

      {:ok, progress_for(profile, business)}
    end)
  end

  defp progress_for(profile, business, facts \\ %{}) do
    org = business.id

    published =
      business.catalog_public and :online_booking in business.enabled_blocks and
        not is_nil(
          case facts do
            %{primary: company} -> Ritmica.Organizations.Registry.primary_release(company)
            _ -> Ritmica.Organizations.Registry.primary_release(org)
          end
        )

    %{
      organization_ready?: profile.setup_step == :complete,
      published?: published,
      next: next_action(profile, business, published, facts)
    }
  end

  defp next_action(%{setup_step: :profile}, _, _, _), do: :profile

  defp next_action(_, %{mode: mode, id: org, enabled_blocks: blocks}, published, facts) do
    cond do
      !facts[:branch] and not Directory.any_branch?(org) ->
        :create_branch

      step = !facts[:catalog] && Catalog.setup_step(org, mode) ->
        step

      step = Ritmica.Scheduling.setup_step(org, mode) ->
        step

      :online_booking not in blocks ->
        :enable_booking

      not published ->
        :preview_booking

      true ->
        :workplace
    end
  end

  def finish(actor, org, revision, attrs) when is_integer(revision) and is_map(attrs) do
    with_owner(actor, org, fn p ->
      organization = Directory.company!(org)
      changes = profile_changeset(p, attrs)

      fields =
        [:name, :country, :owner_kind, :director, :phone, :email, :tax_id, :logo_data] ++
          @director_fields

      # Hash the submitted fields independently of the stored profile for exact replay.
      hash =
        Directory.fingerprint(
          {organization.mode, Map.take(attrs, Enum.map(fields, &Atom.to_string/1)),
           attrs["time_zone"]}
        )

      cond do
        p.setup_step == :complete and p.setup_revision == revision + 1 ->
          if p.setup_fingerprint == hash, do: {:ok, p}, else: {:error, :idempotency_conflict}

        p.setup_step != :profile or p.setup_revision != revision ->
          {:error, {:stale, p.setup_revision}}

        true ->
          with :ok <- capture_initial_details(p, attrs),
               {:ok, updated} <-
                 changes
                 |> change(
                   setup_step: :complete,
                   setup_revision: revision + 1,
                   setup_fingerprint: hash
                 )
                 |> Repo.update(),
               {:ok, _} <-
                 Ritmica.Organizations.Settings.update_name(actor, org, %{name: updated.name}),
               :ok <- workspace(organization.mode, actor, org, updated.name, attrs["time_zone"]),
               {:ok, _} <- Audit.record(actor, org, "owner_setup.completed", org),
               do: {:ok, updated}
      end
    end)
  end

  defp capture_initial_details(
         %{counterparty_id: id, setup_owner_id: id},
         %{"owner_kind" => kind} = attrs
       )
       when is_integer(id) do
    names = director_names(%{director: attrs["director"]})
    values = for key <- @director_fields, do: {key, attrs[Atom.to_string(key)] || names[key]}

    Repo.update_all(
      from(c in Ritmica.Counterparties, where: c.account_id == ^id and is_nil(c.owner_kind)),
      set:
        values ++
          [
            owner_kind: kind,
            country: attrs["country"],
            tax_id: attrs["tax_id"],
            legal_name: attrs["name"]
          ]
    )

    :ok
  end

  defp capture_initial_details(_, _), do: :ok

  defp profile_changeset(p, attrs) do
    changes =
      p
      |> cast(attrs, [:name, :country, :owner_kind, :director, :email, :phone, :tax_id])
      |> cast(attrs, @director_fields)
      |> sync_director(attrs)
      |> profile_logo(Map.get(attrs, "logo_data", Map.get(attrs, :logo_data, :keep)))
      |> validate_required(:name)
      |> validate_length(:name, max: 160)
      |> validate_inclusion(:owner_kind, ~w(individual self_employed sole_trader legal_entity))
      |> validate_format(:email, ~r/^[^\s@]+@[^\s@]+$/)

    if Map.has_key?(attrs, "owner_kind") and get_field(changes, :owner_kind) == "legal_entity",
      do: changes |> validate_required(:tax_id) |> validate_format(:tax_id, ~r/\A[0-9]{10}\z/),
      else: changes
  end

  defp sync_director(changes, attrs) do
    cond do
      Enum.any?(@director_fields, &Map.has_key?(attrs, Atom.to_string(&1))) ->
        names =
          Enum.reduce(@director_fields, director_names(changes.data), fn field, acc ->
            if Map.has_key?(attrs, Atom.to_string(field)),
              do: Map.put(acc, field, get_field(changes, field)),
              else: acc
          end)

        full =
          @director_fields |> Enum.map(&names[&1]) |> Enum.reject(&is_nil/1) |> Enum.join(" ")

        changes = change(changes, names)

        if names == director_names(changes.data),
          do: changes,
          else: put_change(changes, :director, if(full != "", do: full))

      changed?(changes, :director) ->
        change(changes, Map.new(@director_fields, &{&1, nil}))

      true ->
        changes
    end
  end

  defp profile_logo(changes, :keep), do: changes
  defp profile_logo(changes, nil), do: put_change(changes, :logo_url, nil)

  defp profile_logo(changes, bytes) do
    case Ritmica.Media.ImageVariants.catalog_photo(bytes) do
      {:ok, image} -> put_change(changes, :logo_url, image)
      _ -> add_error(changes, :logo_url, "invalid image or larger than 5 MB")
    end
  end

  defp workspace(:pro, _, _, _, _), do: :ok

  defp workspace(:master, actor, org, name, zone) do
    with {:ok, b} <-
           Ritmica.Organizations.BranchSetup.create_branch(actor, org, %{
             name: name,
             time_zone: zone || "Europe/Moscow"
           }),
         {:ok, p} <- Catalog.create_performer(actor, org, %{name: name}),
         {:ok, _} <- Catalog.link_performer_account(actor, org, p.id, actor),
         {:ok, _} <- Catalog.assign_performer(actor, org, b.id, p.id),
         do: :ok
  end

  defp with_owner(actor, org, fun) do
    Access.run_locked(actor, org, :manage, "FOR NO KEY UPDATE", fn member ->
      with true <- member.role == :owner,
           %__MODULE__{} = p <-
             Repo.one(
               from(p in __MODULE__,
                 prefix: "public",
                 where: p.organization_id == ^org and p.setup_owner_id == ^actor,
                 lock: "FOR UPDATE"
               )
             ) do
        fun.(p)
      else
        _ -> {:error, :forbidden}
      end
    end)
  end
end
