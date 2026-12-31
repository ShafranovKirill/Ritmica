defmodule Ritmica.Customers do
  @moduledoc "Organization customer records, staff-scoped search and explicit account ownership."
  import Ecto.Changeset
  import Ecto.Query
  require Ritmica.Search

  alias Ritmica.{Access, Audit, Blocks, OrganizationStorage, Repo}
  alias Ritmica.Customers.{Consent, Customer}
  alias Ritmica.Phone
  alias Ritmica.Customers.Sources.{Account, Branch, Preference, Email}

  def contact_changeset(attrs) do
    Customer.changeset(%Customer{}, attrs, [:name, :phone, :contact_email])
    |> validate_required([:phone])
  end

  def phone_criterion(query) do
    case Phone.normalize(query) do
      {:ok, phone} -> {:phone, phone}
      _ -> {:phone_prefix, String.slice(query, 0, 64)}
    end
  end

  def create_guest(org, branch, attrs) do
    %Customer{organization_id: org, branch_id: branch}
    |> Customer.changeset(attrs, [:name, :phone])
    |> validate_required([:phone])
    |> save_contact([])
  end

  def clear_category(org, id) do
    from(c in Customer, where: c.organization_id == ^org and c.category_id == ^id)
    |> Repo.update_all(set: [category_id: nil])
  end

  def with_marketing_consent(query) do
    latest = latest_marketing_consent() |> select([c], c.granted)
    where(query, subquery(latest) == true)
  end

  defp latest_marketing_consent do
    from(c in Consent,
      where:
        c.organization_id == parent_as(:audience).organization_id and
          c.customer_id == parent_as(:audience).id and c.purpose == "marketing",
      order_by: [desc: c.id],
      limit: 1
    )
  end

  def marketing_contacts(query) do
    from(c in query,
      join: root in Customer,
      on: root.id == c.person_id and root.organization_id == c.organization_id,
      left_lateral_join:
        consent in subquery(select(latest_marketing_consent(), [c], %{granted: c.granted})),
      on: true,
      limit: 1001,
      select: {c, root.account_id, consent.granted}
    )
    |> Repo.all()
  end

  def lock_marketing_contact(org, id) do
    local = lock_contact(org, id)
    root = Repo.get_by!(Customer, organization_id: org, id: local.person_id)
    %{local | account_id: root.account_id}
  end

  def create(actor, organization_id, branch_id, attrs) do
    with_storage(actor, organization_id, :create_customer, fn opts, membership ->
      with :ok <- staff_manager(membership),
           {:ok, branch} <- Access.branch(membership, branch_id, opts),
           :ok <- allow_contact_change(membership, Map.take(attrs, [:birth_date, "birth_date"])),
           {:ok, customer} <-
             insert_customer(
               actor,
               %Customer{organization_id: organization_id, branch_id: branch.id},
               attrs,
               [:name, :phone, :performer_id, :contact_email, :birth_date],
               opts
             ) do
        {:ok, visible_customer(customer, membership)}
      end
    end)
  end

  def create(actor, org, branch, attrs, key) do
    with_locked_storage(actor, org, :create_customer, fn opts, member ->
      with :ok <- staff_manager(member),
           {:ok, _} <- Access.branch(member, branch, opts),
           {:ok, [id]} <-
             Ritmica.Command.run(
               org,
               "customer_create",
               key,
               {actor, branch, attrs},
               fn ->
                 with {:ok, customer} <- create(actor, org, branch, attrs),
                      do: {:ok, [customer.id]}
               end,
               &{:ok, &1},
               opts
             ) do
        get(actor, org, id)
      end
    end)
  end

  def update(actor, organization_id, customer_id, attrs) do
    with_storage(actor, organization_id, :edit_customer, fn opts, membership ->
      with :ok <- staff_manager(membership),
           {:ok, customer} <- scoped_customer(membership, customer_id, opts),
           fields =
             if(Access.contacts?(membership),
               do: [:name, :phone, :performer_id, :contact_email, :birth_date],
               else: [:name, :performer_id]
             ),
           changeset = Customer.changeset(customer, attrs, fields),
           changeset =
             if(changed?(changeset, :phone),
               do: put_change(changeset, :phone_source, :manual),
               else: changeset
             ),
           {:ok, customer} <- save_contact(changeset, opts),
           {:ok, _} <-
             Audit.record(actor, organization_id, "customer.updated", customer.id, nil, nil, opts) do
        {:ok, visible_customer(customer, membership)}
      end
    end)
  end

  def update(actor, org, id, attrs, %DateTime{} = expected, key) do
    with_locked_storage(actor, org, :edit_customer, fn opts, member ->
      with :ok <- staff_manager(member),
           {:ok, _} <- scoped_customer(member, id, opts),
           :ok <- allow_contact_change(member, attrs),
           {:ok, [_]} <-
             Ritmica.Command.run(
               org,
               "customer_update",
               key,
               {actor, id, attrs, expected},
               fn ->
                 case lock_contact(org, id, opts) do
                   %{updated_at: ^expected} ->
                     with {:ok, _} <- update(actor, org, id, attrs), do: {:ok, [id]}

                   _ ->
                     {:error, :stale_customer}
                 end
               end,
               &{:ok, &1},
               opts
             ) do
        get(actor, org, id)
      end
    end)
  end

  defp allow_contact_change(member, attrs) do
    if Enum.any?(
         [:phone, "phone", :contact_email, "contact_email", :birth_date, "birth_date"],
         &Map.has_key?(attrs, &1)
       ),
       do: can_view_contacts(member),
       else: :ok
  end

  def get(actor, organization_id, customer_id) do
    with_storage(actor, organization_id, :customers, fn opts, membership ->
      with {:ok, customer} <- scoped_customer(membership, customer_id, opts),
           do: {:ok, visible_customer(customer, membership)}
    end)
  end

  # A candidate deliberately carries no source branch, CRM fields or other contacts.
  def candidates(actor, org, branch, contact) do
    Access.run(actor, org, :customers, fn member ->
      with :ok <- staff_manager(member),
           :ok <- can_view_contacts(member),
           {:ok, _} <- Access.branch(member, branch),
           {:ok, query} <- exact_contact(org, contact) do
        local =
          from(c in Customer,
            where: c.organization_id == ^org and c.branch_id == ^branch,
            select: c.person_id
          )

        rows =
          Repo.all(
            from(c in query,
              where: c.person_id not in subquery(local),
              order_by: c.id,
              limit: 15,
              select: %{id: c.id, name: c.name, phone: nil, contact_email: nil}
            )
          )

        with :ok <- refs(:contact_candidates, {:location, branch}, :customer, rows),
             do: {:ok, Enum.map(rows, &Map.put(&1, :candidate, contact))}
      end
    end)
  end

  defp exact_contact(org, {:phone, phone}) do
    with {:ok, normalized} <- Phone.normalize(phone) do
      {:ok,
       from(c in Customer,
         where: c.organization_id == ^org and c.id == c.person_id and c.phone == ^normalized
       )}
    end
  end

  defp exact_contact(org, {:email, email}) when is_binary(email) and byte_size(email) in 3..254 do
    with :ok <- email_filter(email),
         do:
           {:ok,
            from(c in Customer,
              where:
                c.organization_id == ^org and c.id == c.person_id and
                  fragment("lower(?) = lower(?)", c.contact_email, ^email)
            )}
  end

  defp exact_contact(_, _), do: {:error, :invalid_filters}

  # Called with server-side picker state. The enclosing operation owns the commit.
  def with_selection(actor, org, branch, %{candidate: contact, id: id, name: name}, fun) do
    Access.run_locked(actor, org, :create_customer, "FOR SHARE", fn member ->
      with :ok <- staff_manager(member),
           :ok <- can_view_contacts(member),
           {:ok, _} <- Access.branch(member, branch),
           {:ok, query} <- exact_contact(org, contact),
           {:ok, source} <-
             Access.found(
               Repo.one(
                 from(c in query,
                   where: c.id == ^id and c.name == ^name,
                   lock: "FOR NO KEY UPDATE"
                 )
               )
             ),
           {:ok, local} <- local_link(source, branch) do
        fun.(local.id)
      end
    end)
  end

  def with_selection(_, _, _, %{id: id}, fun), do: fun.(id)

  @doc false
  def booking_link(org, customer_id, branch_id) do
    Customer
    |> Repo.get_by!(organization_id: org, id: customer_id)
    |> local_link(branch_id)
  end

  @doc false
  def local_link(customer, branch) do
    with {:ok, local} <- ensure_local(customer, branch),
         :ok <- refs(:local_card, {:location, branch}, :customer, [local]) do
      {:ok, local}
    end
  end

  defp ensure_local(%Customer{branch_id: branch} = customer, branch), do: {:ok, customer}

  defp ensure_local(%Customer{organization_id: org, person_id: person}, branch) do
    root = lock_contact(org, person)

    case Repo.get_by(Customer, organization_id: org, person_id: person, branch_id: branch) do
      nil ->
        %Customer{
          organization_id: org,
          branch_id: branch,
          person_id: person,
          name: root.name,
          phone: root.phone,
          phone_source: root.phone_source,
          contact_email: root.contact_email
        }
        |> Repo.insert()

      customer ->
        {:ok, customer}
    end
  end

  def person_ids(org, id) do
    from(c in Customer,
      join: source in Customer,
      on: source.organization_id == c.organization_id and source.person_id == c.person_id,
      where: source.id == ^id and source.organization_id == ^org,
      select: c.id
    )
  end

  def same_person?(org, id, other) do
    same = id == other or Repo.exists?(from(c in person_ids(org, id), where: c.id == ^other))

    if Ritmica.RelationRead.enabled?(:d) and is_integer(id) and is_integer(other) do
      q = %{key: {:customers, :person_match}, scope: :company}

      :ok =
        Ritmica.RelationRead.exists(
          Ritmica.Customers.RelationDirectory,
          q,
          {:customer, id},
          {:customer, other},
          same
        )
    end

    same
  end

  defp refs(key, source, type, rows) do
    Ritmica.RelationRead.references(
      Ritmica.Customers.RelationDirectory,
      {:customers, key},
      source,
      type,
      rows
    )
  end

  def verify_members(category, rows) do
    refs(:category_customers, {:category, category}, :customer, rows)
  end

  def verify_category(customer) do
    rows = if customer.category_id, do: [%{id: customer.category_id}], else: []
    refs(:customer_category, {:customer, customer.id}, :category, rows)
  end

  def search_phone(actor, organization_id, phone) do
    with_storage(actor, organization_id, :customers, fn opts, membership ->
      with :ok <- can_view_contacts(membership),
           {:ok, phone} <- Phone.normalize(phone) do
        results =
          Repo.all(
            from(customer in scoped_customers(membership),
              where: customer.phone == ^phone,
              distinct: customer.person_id,
              order_by: customer.id
            ),
            opts
          )

        with :ok <- refs(:phone_matches, {:account, actor}, :customer, results),
             do: {:ok, results}
      end
    end)
  end

  def search(actor, organization_id, branch_id, criteria, limit \\ 30, after_id \\ 0)

  def search(actor, org, branch, criteria, limit, after_id),
    do: search(actor, org, branch, criteria, limit, after_id, :id)

  def search(actor, organization_id, branch_id, criteria, limit, after_id, sort)
      when branch_id in 1..9_223_372_036_854_775_807 and is_integer(limit) and limit in 1..100 and
             is_integer(after_id) and after_id in 0..9_223_372_036_854_775_807 and
             sort in [:id, :newest, :name] do
    with_storage(actor, organization_id, :customers, fn opts, member ->
      with {:ok, _} <- Access.branch(member, branch_id, opts),
           {:ok, query} <- customer_filter(scoped_customers(member), member, criteria) do
        page =
          customer_page(
            where(query, [c], c.branch_id == ^branch_id),
            member,
            limit,
            after_id,
            sort,
            opts
          )

        {:ok, Map.put(page, :filter, elem(criteria, 0))}
      end
    end)
  end

  def search(_, _, _, _, _, _, _), do: {:error, :invalid_filters}

  def customer_page(query, member, limit, cursor, sort, opts \\ []) do
    query = exclude(query, :order_by)

    ordered =
      case sort do
        :name ->
          ordered = order_by(query, [c], asc: c.name, asc: c.id)

          if cursor == 0 do
            ordered
          else
            anchor = from(c in query, where: c.id == ^cursor, select: %{name: c.name, id: c.id})

            from(c in ordered,
              join: a in subquery(anchor),
              on: c.name > a.name or (c.name == a.name and c.id > a.id)
            )
          end

        :newest ->
          ordered = order_by(query, [c], desc: c.id)
          if cursor == 0, do: ordered, else: where(ordered, [c], c.id < ^cursor)

        :id ->
          from(c in query, where: c.id > ^cursor, order_by: c.id)
      end

    {rows, rest} = ordered |> limit(^(limit + 1)) |> Repo.all(opts) |> Enum.split(limit)

    :ok = refs(:visible_customers, {:account, member.account_id}, :customer, rows)

    %{
      rows: Enum.map(rows, &visible_customer(&1, member)),
      next: if(rest != [], do: List.last(rows).id),
      order: sort
    }
  end

  @doc false
  def customer_filter(query, member, {:phone, value}) do
    with :ok <- can_view_contacts(member),
         {:ok, phone} <- Phone.normalize(value) do
      {:ok, from(c in query, where: c.phone == ^phone)}
    end
  end

  def customer_filter(query, member, {:phone_prefix, value})
      when is_binary(value) and byte_size(value) <= 64 do
    digits = if String.valid?(value), do: String.replace(value, ~r/[+ ().-]/u, ""), else: ""

    with :ok <- can_view_contacts(member),
         true <- Regex.match?(~r/^[0-9]{3,15}$/, digits) do
      digits =
        if String.starts_with?(digits, "8"),
          do: String.replace_prefix(digits, "8", "7"),
          else: digits

      {:ok, from(c in query, where: like(c.phone, ^("+" <> digits <> "%")))}
    else
      false -> {:error, :invalid_phone}
      error -> error
    end
  end

  def customer_filter(query, member, {:email, value})
      when is_binary(value) and byte_size(value) in 1..254 do
    with :ok <- can_view_contacts(member), :ok <- email_filter(value) do
      {:ok,
       from(c in query,
         left_join: p in Preference,
         on: p.customer_id == c.id and p.organization_id == c.organization_id,
         left_join: a in Email,
         prefix: "public",
         on: p.choice == "account" and a.account_id == c.account_id and is_nil(a.revoked_at),
         where:
           Ritmica.Search.contains_ci(c.contact_email, ^value) or
             (p.choice == "local" and
                Ritmica.Search.contains_ci(p.address, ^value)) or
             Ritmica.Search.contains_ci(a.address, ^value)
       )}
    end
  end

  def customer_filter(query, _member, {:name, value})
      when is_binary(value) and byte_size(value) <= 640 do
    if Ritmica.TextValidation.optional_text?(value, 160) do
      name = String.trim(value)
      {:ok, from(c in query, where: Ritmica.Search.contains_ci(c.name, ^name))}
    else
      {:error, :invalid_filters}
    end
  end

  def customer_filter(_, _, _), do: {:error, :invalid_filters}

  defp email_filter(value),
    do:
      if(Ritmica.TextValidation.valid_text?(value, 254),
        do: :ok,
        else: {:error, :invalid_filters}
      )

  # The account comes from authentication, independently of the contact supplied here.
  def create_own(actor, organization_id, branch_id, attrs)
      when is_integer(actor) and is_integer(branch_id) do
    Blocks.with_enabled(organization_id, :online_booking, fn ->
      with {:ok, _} <- Access.found(Repo.get(Account, actor)),
           {:ok, _} <-
             Access.found(Repo.get_by(Branch, id: branch_id, organization_id: organization_id)) do
        Audit.with_source(:customer, actor, fn ->
          insert_customer(
            actor,
            %Customer{organization_id: organization_id, branch_id: branch_id, account_id: actor},
            attrs,
            [:name, :phone]
          )
        end)
      end
    end)
  end

  @doc false
  def upsert_public_contact(account, org, branch, %{name: name, phone: phone, source: source})
      when source in [:verified, :manual] do
    with {:ok, _} <-
           Access.found(
             Repo.one(from(a in Account, where: a.id == ^account, lock: "FOR NO KEY UPDATE"))
           ) do
      customer = Repo.get_by(Customer, organization_id: org, account_id: account)
      attrs = %{name: name, phone: phone}

      case customer do
        nil ->
          new = %Customer{
            organization_id: org,
            branch_id: branch,
            account_id: account,
            phone_source: source
          }

          insert_customer(account, new, attrs, [:name, :phone])

        %Customer{phone_source: :verified} when source == :manual ->
          # A contact entered after VK sign-in must not replace a proven number.
          {:ok, customer}

        %Customer{} ->
          changes =
            customer
            |> Customer.changeset(attrs, [:name, :phone])
            |> validate_required([:phone])
            |> put_change(:phone_source, source)

          with {:ok, customer} <- save_contact(changes, []),
               {:ok, _} <- Audit.record(account, org, "customer.contact_saved", customer.id) do
            {:ok, customer}
          end
      end
    end
  end

  @doc false
  def store_public_consents(_, []), do: :ok

  def store_public_consents(customer, consents) do
    lock_contact(customer.organization_id, customer.id)

    Enum.reduce_while(consents, :ok, fn attrs, :ok ->
      changes =
        Consent.changeset(
          %Consent{
            organization_id: customer.organization_id,
            customer_id: customer.id,
            actor_id: customer.account_id
          },
          attrs
        )

      case Repo.insert(changes) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  def public_contact(org, account) when is_integer(account) do
    Repo.one(
      from(c in Customer,
        where: c.organization_id == ^org and c.account_id == ^account,
        select: %{id: c.id}
      )
    )
  end

  def public_errors({:error, %Ecto.Changeset{data: %Customer{}, errors: errors}}),
    do: {:error, {:invalid_fields, Keyword.keys(errors)}}

  def public_errors(result), do: result

  def get_own(actor, organization_id, customer_id)
      when is_integer(actor) and is_integer(organization_id) and is_integer(customer_id) do
    OrganizationStorage.run(organization_id, fn ->
      row =
        Repo.get_by(Customer,
          id: customer_id,
          organization_id: organization_id,
          account_id: actor
        )

      with :ok <- refs(:own_card, {:account, actor}, :customer, List.wrap(row)),
           do: Access.found(row)
    end)
  end

  def get_own(_, _, _), do: {:error, :not_found}

  def record_consent(actor, organization_id, customer_id, attrs) do
    Access.run(actor, organization_id, :consent, fn membership ->
      with {:ok, customer} <- scoped_customer(membership, customer_id),
           customer = lock_contact(organization_id, customer.id),
           {:ok, consent} <-
             %Consent{organization_id: organization_id, customer_id: customer.id, actor_id: actor}
             |> Consent.changeset(attrs)
             |> Repo.insert(),
           {:ok, _} <-
             Audit.record(actor, organization_id, "customer.consent_recorded", customer.id) do
        {:ok, consent}
      end
    end)
  end

  def record_contact_consent(actor, org, customer_id, attrs) do
    Access.run(actor, org, :consent, fn member ->
      with :ok <- staff_manager(member),
           :ok <- can_view_contacts(member) do
        record_consent(actor, org, customer_id, attrs)
      end
    end)
  end

  def consent_page(actor, org, id, page) do
    Access.run(actor, org, :customers, fn member ->
      with {:ok, customer} <- scoped_customer(member, id) do
        query =
          from(c in Consent,
            where: c.organization_id == ^org and c.customer_id == ^customer.id,
            order_by: [desc: c.id]
          )

        result = Ritmica.ListPage.read(query, page)

        with :ok <- refs(:customer_consents, {:customer, customer.id}, :consent, result.rows),
             do: {:ok, result}
      end
    end)
  end

  def service_consent?(actor, org, id) do
    Access.run(actor, org, :customers, fn member ->
      with {:ok, customer} <- scoped_customer(member, id),
           do: {:ok, consent_granted?(customer, "service_contact")}
    end) == {:ok, true}
  end

  def list_consents(actor, organization_id, customer_id) do
    Access.run(actor, organization_id, :customers, fn membership ->
      with {:ok, customer} <- scoped_customer(membership, customer_id) do
        rows =
          Repo.all(
            from(c in Consent,
              where: c.organization_id == ^organization_id and c.customer_id == ^customer.id,
              order_by: c.id
            )
          )

        with :ok <- refs(:customer_consents, {:customer, customer.id}, :consent, rows),
             do: {:ok, rows}
      end
    end)
  end

  @doc false
  def consent_granted?(%Customer{} = customer, purpose) do
    Repo.one(
      from(c in Consent,
        where:
          c.organization_id == ^customer.organization_id and c.customer_id == ^customer.id and
            c.purpose == ^purpose,
        order_by: [desc: c.id],
        limit: 1,
        select: c.granted
      )
    ) == true
  end

  @doc false
  def lock_contact(org, id, opts \\ []) do
    Repo.one(
      from(c in Customer,
        where: c.organization_id == ^org and c.id == ^id,
        lock: "FOR NO KEY UPDATE"
      ),
      opts
    )
  end

  @doc false
  def service_email_status(actor, org, id) do
    Access.run(actor, org, :customers, fn member ->
      with true <- Access.contacts?(member),
           {:ok, _} <- scoped_customer(member, id) do
        contact = Ritmica.EmailContacts.for_booking(%{customer_id: id, organization_id: org})
        {:ok, contact && %{address: contact.address, verified: true}}
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  def scoped_customer(membership, id, opts \\ [])

  def scoped_customer(membership, id, opts) when is_integer(id),
    do: visible_card(membership, Repo.get(scoped_customers(membership), id, opts))

  def scoped_customer(_, _, _), do: {:error, :not_found}

  defp visible_card(member, row) do
    with :ok <- refs(:visible_customers, {:account, member.account_id}, :customer, List.wrap(row)),
         {:ok, customer} <- Access.found(row),
         :ok <- verify_category(customer),
         do: {:ok, customer}
  end

  @doc false
  def scoped_customers(%Access{} = member) do
    allowed_branches = from(b in Access.branches(member), select: b.id)

    query =
      from(c in Customer,
        where:
          c.organization_id == ^member.organization_id and
            c.branch_id in subquery(allowed_branches)
      )

    if member.role == :performer do
      from(c in query,
        join: p in subquery(Ritmica.Catalog.customer_performer_ids(member)),
        on: p.organization_id == c.organization_id and p.id == c.performer_id
      )
    else
      query
    end
  end

  # Drafts are not reservations. Check again under the transaction lock on save.
  def check_new_phone(actor, org, branch, phone) do
    with_storage(actor, org, :create_customer, fn opts, member ->
      with :ok <- staff_manager(member),
           {:ok, _} <- Access.branch(member, branch, opts),
           {:ok, normalized} <- Phone.normalize(phone),
           :ok <- available_phone(org, normalized, opts) do
        {:ok, normalized}
      end
    end)
  end

  defp save_contact(changeset, opts) do
    with :ok <- reserve_phone(changeset, opts) do
      changeset = exclusion_constraint(changeset, :phone, name: :customers_phone_per_person)

      case Repo.insert_or_update(changeset, Keyword.put(opts, :mode, :savepoint)) do
        {:error,
         %Ecto.Changeset{
           errors: [
             phone: {_, [constraint: :exclusion, constraint_name: "customers_phone_per_person"]}
           ]
         }} ->
          {:error, :customer_exists}

        result ->
          result
      end
    end
  end

  # Lock before reading, so concurrent submissions cannot both see an unused number.
  # The database constraint also covers writers that bypass this check.
  defp reserve_phone(%{valid?: true, data: customer, changes: %{phone: phone}}, opts)
       when is_binary(phone) and phone != customer.phone do
    org = customer.organization_id

    Repo.query!(
      "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
      ["customer-phone:#{org}:#{phone}"],
      log: false
    )

    available_phone(org, phone, opts)
  end

  defp reserve_phone(_, _), do: :ok

  defp available_phone(org, phone, opts) do
    query = from(c in Customer, where: c.organization_id == ^org and c.phone == ^phone)
    if Repo.exists?(query, opts), do: {:error, :customer_exists}, else: :ok
  end

  defp insert_customer(actor, customer, attrs, fields, opts \\ []) do
    changeset = Customer.changeset(customer, attrs, fields)

    changeset =
      if customer.account_id, do: validate_required(changeset, [:phone]), else: changeset

    with {:ok, customer} <- save_contact(changeset, opts),
         {:ok, _} <-
           Audit.record(
             actor,
             customer.organization_id,
             "customer.created",
             customer.id,
             nil,
             nil,
             opts
           ) do
      {:ok, customer}
    end
  end

  defp with_storage(actor, org, action, fun) do
    Ritmica.Access.for_account(actor, org, action, fn context, member ->
      fun.([prefix: OrganizationStorage.prefix(context)], member)
    end)
  end

  defp with_locked_storage(actor, org, action, fun) do
    Ritmica.Access.for_account_locked(actor, org, action, "FOR SHARE", fn context, member ->
      fun.([prefix: OrganizationStorage.prefix(context)], member)
    end)
  end

  @doc false
  def visible_customer(customer, membership) do
    if Access.contacts?(membership),
      do: customer,
      else: %{customer | phone: nil, phone_source: nil, contact_email: nil, birth_date: nil}
  end

  defp staff_manager(%Access{role: role}) when role in [:owner, :admin], do: :ok
  defp staff_manager(_), do: {:error, :forbidden}

  defp can_view_contacts(membership) do
    if Access.contacts?(membership), do: :ok, else: {:error, :forbidden}
  end

  def create_for_entry(actor, org, branch, {:new, attrs}, key) do
    case create(actor, org, branch, attrs, key <> "-customer") do
      {:error, errors} when is_map(errors) -> {:error, {:customer_fields, errors}}
      other -> other
    end
  end

  def create_for_entry(_, _, _, {:invalid, errors}, _), do: {:error, {:customer_fields, errors}}

  def with_entry_customer(actor, org, branch, input, key, fun) do
    case input do
      {:existing, id} ->
        fun.(id)

      {:selected, picked} ->
        with_selection(actor, org, branch, picked, fun)

      draft ->
        with {:ok, customer} <- create_for_entry(actor, org, branch, draft, key),
             do: fun.(customer.id)
    end
  end
end
