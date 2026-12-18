defmodule Ritmica.Counterparties do
  use Ecto.Schema
  import Ecto.Query
  import Ecto.Changeset
  alias Ritmica.{Access, Audit, Identity, Repo, Workplace}
  alias Identity.{Account, Membership}
  alias Ritmica.Organizations.{Organization, OwnerSetup}

  @schema_prefix "public"
  @primary_key {:account_id, :id, autogenerate: false}
  @tax_regimes ~w(general simplified patent professional_income automated_simplified agricultural)
  @vat_modes ~w(no_vat standard reduced)
  @directory_fields ~w(account_id owner_kind legal_name country tax_id phone director_last_name director_first_name director_patronymic)a

  schema "counterparties" do
    field(:country, :string, default: "Россия", redact: true)

    for field <-
          ~w(owner_kind legal_name tax_id phone director_last_name director_first_name director_patronymic
             registration_address ogrnip ogrn kpp tax_regime vat_mode bank_name bank_bik
             settlement_account correspondent_account)a do
      field(field, :string, redact: true)
    end
  end

  def profile_values(%__MODULE__{} = profile) do
    Map.new(__schema__(:fields), fn key -> {Atom.to_string(key), Map.fetch!(profile, key)} end)
  end

  def directory(actor), do: directory(actor, :all)
  def directory_page(actor, page), do: directory_page(actor, page, %{})

  def directory_page(actor, page, filters),
    do: directory(actor, {:page, page, filters})

  def lookup(actor, id), do: directory(actor, {:id, id})

  def organization_options(actor) do
    Access.run_operator(actor, fn ->
      {:ok,
       Repo.all(
         from(o in Organization, order_by: [o.name, o.id], select: %{id: o.id, name: o.name})
       )}
    end)
  end

  defp directory(actor, criteria) do
    Access.run_operator(actor, fn ->
      query =
        from(p in __MODULE__,
          join: a in Account,
          on: a.id == p.account_id,
          left_join: c in Workplace.Credential,
          on: c.account_id == a.id,
          order_by: [a.name, a.id]
        )

      result =
        case criteria do
          :all ->
            %{rows: Repo.all(directory_select(query), log: false)}

          {:page, page, filters} ->
            query
            |> filter_directory(filters)
            |> directory_select()
            |> Ritmica.ListPage.read(page, log: false)

          {:id, id} ->
            result =
              from([p, a, c] in query,
                where: a.id == ^id,
                select: %{profile: p, id: a.id, name: a.name, email: c.address}
              )

            %{rows: Repo.all(result, log: false)}
        end

      ids = Enum.map(result.rows, & &1.id)

      links =
        Repo.all(
          from(m in Membership,
            join: o in Organization,
            on: o.id == m.organization_id,
            where: m.account_id in ^ids and m.role == :owner and is_nil(m.revoked_at),
            order_by: [o.name, o.id],
            select: %{
              account_id: m.account_id,
              id: o.id,
              name: o.name
            }
          )
        )

      by_account = Enum.group_by(links, & &1.account_id)
      rows = Enum.map(result.rows, &Map.put(&1, :organizations, Map.get(by_account, &1.id, [])))

      case criteria do
        :all -> {:ok, rows}
        {:id, _} -> Access.found(List.first(rows))
        {:page, _, _} -> {:ok, %{result | rows: rows}}
      end
    end)
  end

  defp directory_select(query) do
    fields = @directory_fields

    from([p, a, c] in query,
      select: %{profile: struct(p, ^fields), id: a.id, name: a.name, email: c.address}
    )
  end

  defp filter_directory(query, filters) when is_map(filters) do
    query
    |> search_directory(Map.get(filters, "q", filters[:q]))
    |> filter_organization(Map.get(filters, "organization", filters[:organization]))
  end

  defp filter_directory(query, _), do: query

  defp search_directory(query, term) when is_binary(term) do
    term = term |> String.trim() |> String.slice(0, 160) |> String.downcase()

    if term == "" do
      query
    else
      phones = phone_patterns(term)

      from([p, a, _] in query,
        where:
          fragment("strpos(lower(?), ?) > 0", a.name, ^term) or
            (p.owner_kind in ["sole_trader", "legal_entity"] and
               fragment("strpos(lower(?), ?) > 0", p.legal_name, ^term)) or
            fragment(
              "strpos(lower(concat_ws(' ', ?, ?, ?)), ?) > 0",
              p.director_last_name,
              p.director_first_name,
              p.director_patronymic,
              ^term
            ) or
            fragment(
              "strpos(lower(concat_ws(' ', ?, ?, ?)), ?) > 0",
              p.director_first_name,
              p.director_last_name,
              p.director_patronymic,
              ^term
            ) or
            fragment(
              "regexp_replace(?, '[^0-9]', '', 'g') LIKE ANY(?)",
              p.phone,
              type(^phones, {:array, :string})
            )
      )
    end
  end

  defp search_directory(query, _), do: query

  defp phone_patterns(term) do
    if Regex.match?(~r/\A[0-9+().\s-]+\z/u, term) do
      case String.replace(term, ~r/[^0-9]/, "") do
        "" ->
          []

        <<prefix, rest::binary-size(10)>> when prefix in [?7, ?8] ->
          ["%#{rest}%"]

        <<prefix, rest::binary>> when prefix in [?7, ?8] and byte_size(rest) in 1..9 ->
          alternative = if prefix == ?7, do: "8", else: "7"
          ["%#{<<prefix>>}#{rest}%", "#{alternative}#{rest}%"]

        digits ->
          ["%#{digits}%"]
      end
    else
      []
    end
  end

  defp filter_organization(query, organization)
       when organization in ["unassigned", :unassigned] do
    from([p, _, _] in query, where: p.account_id not in subquery(active_owners()))
  end

  defp filter_organization(query, organization) do
    case organization_id(organization) do
      nil ->
        query

      id ->
        accounts = from(m in active_owners(), where: m.organization_id == ^id)
        from([p, _, _] in query, where: p.account_id in subquery(accounts))
    end
  end

  defp active_owners do
    from(m in Membership,
      where: m.role == :owner and is_nil(m.revoked_at),
      select: m.account_id
    )
  end

  defp organization_id(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} -> organization_id(id)
      _ -> nil
    end
  end

  defp organization_id(id) when is_integer(id) and id in 1..9_223_372_036_854_775_807, do: id
  defp organization_id(_), do: nil

  def create(actor, attrs) do
    Access.run_operator(actor, fn ->
      with {:ok, account} <- Identity.create_account(%{name: attrs["name"]}),
           {:ok, _} <-
             Workplace.provision_staff_password(
               account.id,
               nil,
               attrs["email"],
               attrs["password"] || ""
             ),
           {:ok, profile} <-
             %__MODULE__{account_id: account.id} |> changeset(attrs) |> Repo.insert(log: false),
           {:ok, _} <- Audit.record(actor, nil, "counterparty.created", account.id),
           do: {:ok, profile}
    end)
  end

  def update(actor, id, attrs) do
    Access.run_operator(actor, fn ->
      with {:ok, profile} <- Access.found(Repo.get(__MODULE__, id, log: false)),
           {:ok, _} <- Account.changeset(Repo.get!(Account, id), attrs) |> Repo.update(),
           {:ok, saved} <- changeset(profile, attrs) |> Repo.update(log: false),
           {:ok, _} <- Audit.record(actor, nil, "counterparty.updated", id),
           do: {:ok, saved}
    end)
  end

  defp changeset(profile, attrs) do
    changes =
      profile
      |> cast(attrs, __schema__(:fields) -- [:account_id])
      |> default_country()
      |> require_owner_kind()
      |> validate_inclusion(:owner_kind, ~w(individual self_employed sole_trader legal_entity))
      |> validate_tax_regime()
      |> validate_inclusion(:vat_mode, @vat_modes)
      |> normalize_vat()
      |> validate_format(:ogrnip, ~r/\A[0-9]{15}\z/)
      |> validate_format(:ogrn, ~r/\A[0-9]{13}\z/)
      |> validate_format(:kpp, ~r/\A[0-9]{4}[0-9A-Z]{2}[0-9]{3}\z/)
      |> validate_format(:bank_bik, ~r/\A[0-9]{9}\z/)
      |> validate_format(:settlement_account, ~r/\A[0-9]{20}\z/)
      |> validate_format(:correspondent_account, ~r/\A[0-9]{20}\z/)
      |> validate_length(:legal_name, max: 300)
      |> validate_length(:registration_address, max: 500)
      |> validate_length(:bank_name, max: 300)

    validate_business_identity(changes)
  end

  defp validate_business_identity(changeset) do
    kind = get_field(changeset, :owner_kind)

    changeset =
      if kind == "legal_entity" &&
           Enum.any?([:owner_kind, :legal_name, :tax_id], &changed_field?(changeset, &1)),
         do: validate_required(changeset, [:legal_name, :tax_id]),
         else: changeset

    value = get_field(changeset, :tax_id)

    if Enum.any?([:owner_kind, :tax_id], &changed_field?(changeset, &1)) &&
         is_binary(value) && !valid_tax_number?(kind, value),
       do: add_error(changeset, :tax_id, "has invalid format"),
       else: changeset
  end

  defp valid_tax_number?("legal_entity", value), do: Regex.match?(~r/\A[0-9]{10}\z/, value)
  defp valid_tax_number?(_, value), do: Regex.match?(~r/\A[0-9]{12}\z/, value)

  defp tax_regimes("individual"), do: []
  defp tax_regimes("self_employed"), do: ["professional_income"]
  defp tax_regimes("sole_trader"), do: @tax_regimes
  defp tax_regimes("legal_entity"), do: @tax_regimes -- ["patent", "professional_income"]
  defp tax_regimes(_), do: []

  defp validate_tax_regime(changeset) do
    kind = get_field(changeset, :owner_kind)
    regime = get_field(changeset, :tax_regime)
    allowed = tax_regimes(kind)

    changeset =
      cond do
        is_nil(regime) or regime in allowed ->
          changeset

        changed_field?(changeset, :tax_regime) ->
          add_error(changeset, :tax_regime, "is invalid")

        changed_field?(changeset, :owner_kind) ->
          put_change(changeset, :tax_regime, nil)

        true ->
          changeset
      end

    if kind == "self_employed" && changed_field?(changeset, :owner_kind) &&
         is_nil(get_field(changeset, :tax_regime)),
       do: put_change(changeset, :tax_regime, "professional_income"),
       else: changeset
  end

  defp normalize_vat(changeset) do
    kind = get_field(changeset, :owner_kind)
    regime = get_field(changeset, :tax_regime)
    vat = get_field(changeset, :vat_mode)
    touched = Enum.any?([:owner_kind, :tax_regime, :vat_mode], &changed_field?(changeset, &1))

    cond do
      !touched ->
        changeset

      kind == "individual" && changed_field?(changeset, :vat_mode) && vat != nil ->
        add_error(changeset, :vat_mode, "is invalid")

      kind == "individual" ->
        put_change(changeset, :vat_mode, nil)

      (kind == "self_employed" or regime == "professional_income") &&
        changed_field?(changeset, :vat_mode) && vat not in [nil, "no_vat"] ->
        add_error(changeset, :vat_mode, "is invalid")

      kind == "self_employed" or regime == "professional_income" ->
        put_change(changeset, :vat_mode, "no_vat")

      true ->
        changeset
    end
  end

  defp changed_field?(changeset, field), do: Map.has_key?(changeset.changes, field)

  defp require_owner_kind(changeset) do
    if Ecto.get_meta(changeset.data, :state) == :built || changed_field?(changeset, :owner_kind),
      do: validate_required(changeset, :owner_kind),
      else: changeset
  end

  defp default_country(changeset) do
    if get_field(changeset, :country) in [nil, ""],
      do: put_change(changeset, :country, "Россия"),
      else: changeset
  end

  @doc "Whether the business details for the selected status are filled in."
  def requisites_complete?(%__MODULE__{owner_kind: kind} = profile) do
    basic = [:director_first_name, :director_last_name, :tax_id]

    required =
      case kind do
        "individual" ->
          basic

        "self_employed" ->
          basic ++ [:tax_regime]

        "sole_trader" ->
          basic ++ [:legal_name, :ogrnip, :registration_address, :tax_regime, :vat_mode]

        "legal_entity" ->
          basic ++ [:legal_name, :ogrn, :kpp, :registration_address, :tax_regime, :vat_mode]

        _ ->
          nil
      end

    if required do
      Enum.all?(required, fn field ->
        case Map.fetch!(profile, field) do
          value when is_binary(value) -> String.trim(value) != ""
          _ -> false
        end
      end) && valid_tax_number?(kind, profile.tax_id) &&
        (kind == "individual" or profile.tax_regime in tax_regimes(kind))
    else
      false
    end
  end

  def assign_owner(actor, org, id) when is_integer(org) and is_integer(id) do
    Access.run_operator(actor, fn ->
      Ritmica.OrganizationStorage.run(org, fn ->
        with {:ok, _} <- Access.lock_organization(org),
             {:ok, _} <- Access.found(Repo.get(__MODULE__, id)),
             {:ok, member} <- grant(org, id),
             {:ok, _} <-
               sync_profile(org),
             {:ok, _} <- Audit.record(actor, org, "operator.counterparty_assigned", id) do
          Identity.revoke_pending_invitations(org, id)
          {:ok, member}
        end
      end)
    end)
  end

  def assign_owner(_, _, _), do: {:error, :not_found}

  defp sync_profile(org) do
    profile = Repo.get!(OwnerSetup, org)

    active =
      Repo.all(
        from(m in Membership,
          where: m.organization_id == ^org and m.role == :owner and is_nil(m.revoked_at),
          order_by: m.account_id,
          select: m.account_id
        )
      )

    changes =
      if profile.counterparty_id && profile.counterparty_id not in active,
        do: [counterparty_id: nil],
        else: []

    # Keep managed scheduling enabled while a pending studio waits for its next owner.
    changes =
      if profile.setup_step == :profile && active != [] &&
           profile.setup_owner_id not in active do
        Keyword.put(changes, :setup_owner_id, hd(active))
      else
        changes
      end

    Repo.update(change(profile, changes))
  end

  defp grant(org, id) do
    case Repo.get_by(Membership, organization_id: org, account_id: id) do
      nil -> Repo.insert(%Membership{organization_id: org, account_id: id, role: :owner})
      %{role: :owner} = m -> m |> change(revoked_at: nil, dismissed_at: nil) |> Repo.update()
      _ -> {:error, :role_conflict}
    end
  end

  def revoke(actor, org, id) when is_integer(org) and is_integer(id) do
    result =
      Access.run_operator(actor, fn ->
        Ritmica.OrganizationStorage.run(org, fn ->
          with {:ok, _} <- Access.lock_organization(org),
               {:ok, m} <-
                 Access.found(
                   Repo.get_by(Membership, organization_id: org, account_id: id, role: :owner)
                 ),
               {:ok, _} <- m |> change(revoked_at: DateTime.utc_now()) |> Repo.update(),
               {:ok, _} <- sync_profile(org),
               {:ok, event} <- Audit.record(actor, org, "membership.revoked", m.id) do
            Identity.revoke_pending_invitations(org, id)
            {:ok, event}
          end
        end)
      end)

    if match?({:ok, _}, result),
      do:
        Phoenix.PubSub.broadcast(
          Ritmica.PubSub,
          Workplace.access_topic(id),
          :workplace_access_changed
        )

    result
  end

  def revoke(_, _, _), do: {:error, :not_found}
end
