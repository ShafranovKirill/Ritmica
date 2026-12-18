defmodule Ritmica.Waitlist do
  @moduledoc "Staff-managed individual waitlist. An invitation points to a slot without holding it."
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, Audit, Customers, Publication, Repo, Scheduling}
  alias Ritmica.Catalog.{Performer, Service}
  alias Ritmica.Customers.Customer
  alias Ritmica.Channels.{SMSAero, Tokens}
  alias Ritmica.Scheduling.{Calendar, Offers, Scope}
  alias __MODULE__.SMSWorker

  defmodule Entry do
    use Ecto.Schema

    schema "wait_entries" do
      field(:organization_id, :id)
      field(:customer_id, :id)
      field(:branch_id, :id)
      field(:service_id, :id)
      field(:performer_id, :id)
      field(:from_date, :date)
      field(:to_date, :date)
      field(:closed_at, :utc_datetime_usec)
      timestamps(type: :utc_datetime_usec)
    end
  end

  defmodule Invitation do
    use Ecto.Schema

    schema "wait_invitations" do
      field(:entry_id, :id)
      field(:token_hash, :binary, redact: true)
      field(:performer_id, :id)
      field(:starts_at, :utc_datetime_usec)
      field(:delivery_status, :string)
      field(:requested_at, :utc_datetime_usec)
      field(:recipient_digest, :binary, redact: true)
      field(:recipient_hint, :string)
      field(:provider_id, :string)
    end
  end

  def add(actor, org, attrs) when is_map(attrs) do
    manage(actor, org, fn member ->
      fields = [:customer_id, :branch_id, :service_id, :performer_id, :from_date, :to_date]

      with {:ok, entry} <-
             %Entry{organization_id: org}
             |> cast(attrs, fields)
             |> validate_required(fields -- [:performer_id])
             |> apply_action(:insert),
           {:ok, branch} <- Access.branch(member, entry.branch_id),
           {:ok, customer} <- Customers.scoped_customer(member, entry.customer_id),
           true <-
             customer.branch_id == branch.id and
               Date.compare(entry.from_date, entry.to_date) != :gt,
           [_ | _] <-
             Offers.for_service(branch, entry.service_id, entry.performer_id || :any, member),
           {:ok, entry} <- Repo.insert(entry),
           {:ok, _} <- Audit.record(actor, org, "wait_entry.added", entry.id) do
        {:ok, entry}
      else
        [] -> {:error, :invalid_selection}
        false -> {:error, :invalid_selection}
        error -> error
      end
    end)
  end

  def add(actor, org, %{"branch_id" => branch} = attrs, key) do
    manage(actor, org, fn member ->
      with {:ok, _} <- Access.branch(member, branch) do
        Ritmica.Scheduling.Command.run(
          org,
          "wait_entry_add",
          key,
          {actor, attrs},
          fn ->
            with {:ok, entry} <- add(actor, org, attrs), do: {:ok, [entry.id]}
          end,
          &{:ok, &1}
        )
      end
    end)
  end

  def list(actor, org, branch) do
    manage(actor, org, fn member ->
      with {:ok, _} <- Access.branch(member, branch) do
        {:ok,
         Repo.all(
           from(e in Entry,
             where: e.organization_id == ^org and e.branch_id == ^branch and is_nil(e.closed_at),
             order_by: e.id
           )
         )}
      end
    end)
  end

  def overview(actor, org, branch, day \\ nil) do
    with_overview(actor, org, branch, fn query ->
      {:ok, query |> for_day(day) |> order_by([e], e.id) |> Repo.all()}
    end)
  end

  def overview_page(actor, org, branch, sort, page, selected_id) do
    with_overview(actor, org, branch, fn query ->
      ordered =
        case sort do
          "customer" -> order_by(query, [e, c], [fragment("lower(?)", c.name), e.id])
          "service" -> order_by(query, [e, _, s], [fragment("lower(?)", s.name), e.id])
          "date" -> order_by(query, [e], [e.from_date, e.id])
          _ -> order_by(query, [e], e.id)
        end

      result = Ritmica.ListPage.read(ordered, page)
      selected = if selected_id, do: Repo.one(where(query, [e], e.id == ^selected_id))
      {:ok, Map.put(result, :selected, selected)}
    end)
  end

  defp with_overview(actor, org, branch, fun) do
    manage(actor, org, fn member ->
      with {:ok, _} <- Access.branch(member, branch) do
        fun.(
          from(e in Entry,
            join: c in Customer,
            on: c.id == e.customer_id and c.organization_id == e.organization_id,
            join: s in Service,
            on: s.id == e.service_id and s.organization_id == e.organization_id,
            left_join: p in Performer,
            on: p.id == e.performer_id and p.organization_id == e.organization_id,
            where: e.organization_id == ^org and e.branch_id == ^branch and is_nil(e.closed_at),
            select: %{
              id: e.id,
              customer: c.name,
              customer_id: c.id,
              service: s.name,
              performer: p.name,
              service_id: e.service_id,
              performer_id: e.performer_id,
              from_date: e.from_date,
              to_date: e.to_date
            }
          )
        )
      end
    end)
  end

  defp for_day(query, nil), do: query

  defp for_day(query, %Date{} = day),
    do: where(query, [entry], entry.from_date <= ^day and entry.to_date >= ^day)

  def close(actor, org, id) when is_integer(id) do
    manage(actor, org, fn member ->
      with {:ok, entry} <- lock_entry(org, id),
           {:ok, _} <- Access.branch(member, entry.branch_id),
           {:ok, entry} <- close_once(actor, entry) do
        {:ok, entry}
      end
    end)
  end

  defp close_once(_, %{closed_at: closed} = entry) when not is_nil(closed), do: {:ok, entry}

  defp close_once(actor, entry) do
    with {:ok, entry} <- Repo.update(change(entry, closed_at: DateTime.utc_now())),
         {:ok, _} <- Audit.record(actor, entry.organization_id, "wait_entry.closed", entry.id) do
      {:ok, entry}
    end
  end

  def candidates(actor, org, branch_id, service_id, performer_id, %DateTime{} = starts_at)
      when is_integer(service_id) and is_integer(performer_id) do
    manage(actor, org, fn member ->
      with {:ok, branch} <- Access.branch(member, branch_id),
           :ok <- available(actor, branch, service_id, performer_id, starts_at) do
        day = Calendar.local_date(starts_at, branch)

        {:ok,
         Repo.all(
           from(e in Entry,
             where:
               e.organization_id == ^org and e.branch_id == ^branch_id and
                 e.service_id == ^service_id and is_nil(e.closed_at) and e.from_date <= ^day and
                 e.to_date >= ^day and
                 (is_nil(e.performer_id) or e.performer_id == ^performer_id),
             order_by: e.id
           )
         )}
      end
    end)
  end

  def invite(actor, org, entry_id, performer_id, %DateTime{} = starts_at)
      when is_integer(entry_id) and is_integer(performer_id) do
    manage(actor, org, fn member ->
      with {:ok, entry} <- lock_entry(org, entry_id),
           {:ok, organization} <- bookable(actor, member, entry, performer_id, starts_at),
           token = Tokens.generate(),
           {:ok, _} <- insert_invitation(actor, entry, performer_id, starts_at, token) do
        {:ok, invitation_url(organization, token)}
      end
    end)
  end

  def invite_sms(actor, org, entry_id, performer, %DateTime{} = starts_at)
      when is_integer(entry_id) and is_integer(performer) do
    starts_at = DateTime.shift_zone!(starts_at, "Etc/UTC")

    manage(actor, org, fn member ->
      with {:ok, entry} <- lock_entry(org, entry_id),
           {:ok, _} <- Access.branch(member, entry.branch_id),
           {:ok, phone} <- sms_contact(member, entry) do
        token = sms_token(entry.id, performer, starts_at, Repo.studio_id())

        case Repo.get_by(Invitation, token_hash: Tokens.hash(token)) do
          %Invitation{} = invitation ->
            {:ok, invitation.id}

          nil ->
            with {:ok, _} <- bookable(actor, member, entry, performer, starts_at),
                 {:ok, invitation} <-
                   insert_invitation(actor, entry, performer, starts_at, token, phone),
                 {:ok, _} <-
                   Oban.insert(SMSWorker.new(%{id: invitation.id, actor: actor, org: org})) do
              {:ok, invitation.id}
            end
        end
      end
    end)
  end

  def sms_recipient(actor, org, entry_id) do
    manage(actor, org, fn member ->
      with {:ok, entry} <- lock_entry(org, entry_id),
           {:ok, _} <- Access.branch(member, entry.branch_id),
           :ok <- publication_enabled(org),
           {:ok, phone} <- sms_contact(member, entry) do
        {:ok, mask_phone(phone)}
      end
    end)
  end

  def sms_deliveries(actor, org, branch, filters \\ %{}) do
    Access.run(actor, org, :waitlist, fn member ->
      with true <- member.role == :owner or member.role == :admin,
           {:ok, _} <- Access.branch(member, branch) do
        limit = Map.get(filters, :limit, 100)
        show_recipient? = Access.contacts?(member)

        query =
          from(i in Invitation,
            join: e in Entry,
            on: i.entry_id == e.id,
            where:
              e.organization_id == ^org and e.branch_id == ^branch and
                not is_nil(i.delivery_status),
            order_by: [desc: i.id],
            limit: ^limit,
            select: %{
              id: i.id,
              entry_id: e.id,
              closed_at: e.closed_at,
              status: i.delivery_status,
              date: i.requested_at,
              recipient: fragment("CASE WHEN ? THEN ? END", ^show_recipient?, i.recipient_hint)
            }
          )

        query =
          Enum.reduce(Map.take(filters, [:from, :until, :status, :before, :id]), query, fn
            {:from, value}, q -> where(q, [i], i.requested_at >= ^value)
            {:until, value}, q -> where(q, [i], i.requested_at < ^value)
            {:status, value}, q -> where(q, [i], i.delivery_status == ^to_string(value))
            {:before, id}, q -> where(q, [i], i.id < ^id)
            {:id, id}, q -> where(q, [i], i.id == ^id)
          end)

        query =
          case filters[:entry_ids] do
            nil -> query
            ids -> query |> where([i], i.entry_id in ^ids) |> distinct([i], i.entry_id)
          end

        {:ok, Repo.all(query)}
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  @doc false
  def process_sms(actor, org, id) do
    case claim_sms(actor, org, id) do
      {:ok, {phone, body}} ->
        message = %{organization_id: org, phone: phone, event: :waitlist, body: body}
        outcome = Ritmica.Notifications.dispatch(:sms, message)

        case outcome do
          {:accepted, provider_id} ->
            set_sms_status(org, id, "unknown", "accepted", provider_id)
            {:snooze, 60}

          {:delivered, provider_id} ->
            set_sms_status(org, id, "unknown", "delivered", provider_id)

          :failed ->
            set_sms_status(org, id, "unknown", "failed")

          :unavailable ->
            set_sms_status(org, id, "unknown", "channel_unavailable")

          _ ->
            :ok
        end

      {:ok, :reconcile} ->
        reconcile_sms(org, id)

      {:error, reason} ->
        status =
          if reason in [:forbidden, :channel_unavailable, :recipient_changed],
            do: Atom.to_string(reason),
            else: "unavailable"

        set_sms_status(org, id, "pending", status)
    end
  end

  defp reconcile_sms(org, id) do
    case Ritmica.OrganizationStorage.run(org, fn -> Access.found(Repo.get(Invitation, id)) end) do
      {:ok, invitation} ->
        case Ritmica.Notifications.delivery_status(:sms, org, invitation.provider_id) do
          :delivered ->
            set_sms_status(org, id, "accepted", "delivered", invitation.provider_id)

          :failed ->
            set_sms_status(org, id, "accepted", "failed", invitation.provider_id)

          _ ->
            if DateTime.diff(DateTime.utc_now(), invitation.requested_at, :minute) < 30,
              do: {:snooze, 60},
              else: :ok
        end

      {:error, :not_found} ->
        :ok

      error ->
        Ritmica.OrganizationJobs.result(error)
    end
  end

  defp claim_sms(actor, org, id) do
    manage(actor, org, fn member ->
      with {:ok, invitation} <- Access.found(Repo.get(Invitation, id)),
           {:ok, entry} <- lock_entry(org, invitation.entry_id),
           {:ok, _} <- Access.branch(member, entry.branch_id),
           %Invitation{delivery_status: "pending"} <- Repo.get(Invitation, id),
           {:ok, phone} <- sms_contact(member, entry),
           true <-
             phone_digest(entry.id, phone) == invitation.recipient_digest ||
               {:error, :recipient_changed},
           {:ok, organization} <-
             bookable(actor, member, entry, invitation.performer_id, invitation.starts_at) do
        token =
          Enum.find([Repo.studio_id(), nil], fn scope ->
            Tokens.hash(sms_token(entry.id, invitation.performer_id, invitation.starts_at, scope)) ==
              invitation.token_hash
          end)

        token = sms_token(entry.id, invitation.performer_id, invitation.starts_at, token)

        if Tokens.hash(token) == invitation.token_hash do
          set_sms_status(org, id, "pending", "unknown")

          {:ok,
           {phone,
            "Ritmica. Освободилось время для записи: " <> invitation_url(organization, token)}}
        else
          {:error, :unavailable}
        end
      else
        %Invitation{delivery_status: "accepted"} -> {:ok, :reconcile}
        {:error, _} = error -> error
        _ -> {:error, :not_found}
      end
    end)
  end

  defp set_sms_status(org, id, from, status, provider_id \\ nil) do
    Ritmica.OrganizationStorage.run(org, fn ->
      Repo.update_all(from(i in Invitation, where: i.id == ^id and i.delivery_status == ^from),
        set: [delivery_status: status, provider_id: provider_id]
      )

      {:ok, :ok}
    end)
    |> Ritmica.OrganizationJobs.result()
  end

  defp sms_contact(member, entry) do
    with true <- Access.contacts?(member),
         true <- SMSAero.configured?(entry.organization_id) || {:error, :channel_unavailable},
         {:ok, customer} <- Customers.scoped_customer(member, entry.customer_id),
         phone when is_binary(phone) <- customer.phone do
      {:ok, phone}
    else
      false -> {:error, :forbidden}
      {:error, _} = error -> error
      _ -> {:error, :channel_unavailable}
    end
  end

  defp bookable(actor, member, entry, performer, starts_at) do
    org = member.organization_id

    with {:ok, organization} <- Access.found(Ritmica.Blocks.lock_organization(org, "FOR SHARE")),
         :ok <- publication_enabled(org),
         {:ok, branch} <- Access.branch(member, entry.branch_id),
         true <- is_nil(entry.closed_at) and entry.performer_id in [nil, performer],
         day = Calendar.local_date(starts_at, branch),
         true <-
           Date.compare(day, entry.from_date) != :lt and Date.compare(day, entry.to_date) != :gt,
         :ok <- available(actor, branch, entry.service_id, performer, starts_at),
         {:ok, public} <-
           Scheduling.public_availability(
             organization.slug,
             branch.id,
             entry.service_id,
             day,
             performer
           ),
         true <- slot?(public, starts_at) do
      {:ok, organization}
    else
      false -> {:error, :unavailable}
      error -> error
    end
  end

  defp publication_enabled(org) do
    with :ok <- Scope.allow_public(org),
         {:ok, _, _} <- Publication.current(org) do
      :ok
    else
      _ -> {:error, :form_unpublished}
    end
  end

  defp insert_invitation(actor, entry, performer, time, token, phone \\ nil) do
    with {:ok, invitation} <-
           Repo.insert(%Invitation{
             entry_id: entry.id,
             token_hash: Tokens.hash(token),
             performer_id: performer,
             starts_at: DateTime.shift_zone!(time, "Etc/UTC"),
             delivery_status: if(phone, do: "pending"),
             requested_at: if(phone, do: DateTime.utc_now()),
             recipient_digest: if(phone, do: phone_digest(entry.id, phone)),
             recipient_hint: if(phone, do: mask_phone(phone))
           }),
         {:ok, _} <-
           Audit.record(actor, entry.organization_id, "wait_invitation.created", invitation.id) do
      {:ok, invitation}
    end
  end

  defp mask_phone(phone), do: "••••" <> String.slice(phone, -4, 4)

  defp phone_digest(entry, phone), do: digest("wait-sms-recipient:#{entry}:" <> phone)

  defp sms_token(entry, performer, time, studio) do
    source = if studio, do: "org-#{studio}:", else: ""

    digest("wait-sms:#{source}#{entry}:#{performer}:#{DateTime.to_unix(time, :microsecond)}")
    |> Base.url_encode64(padding: false)
  end

  defp digest(data),
    do: :crypto.mac(:hmac, :sha256, RitmicaWeb.Endpoint.config(:secret_key_base), data)

  defp invitation_url(organization, token),
    do: Publication.permanent_url(organization.slug) <> "?invite=" <> token

  defmodule SMSWorker do
    use Oban.Worker, queue: :notifications, max_attempts: 1

    @impl Oban.Worker
    def timeout(_job), do: :timer.seconds(15)

    @impl Oban.Worker
    def perform(%Oban.Job{args: %{"actor" => actor, "org" => org, "id" => id}}),
      do: Ritmica.Waitlist.process_sms(actor, org, id)
  end

  def resolve(org, token) do
    if Tokens.valid?(token) do
      now = DateTime.utc_now()
      hash = Tokens.hash(token)

      Repo.one(
        from(i in Invitation,
          join: e in Entry,
          on: e.id == i.entry_id,
          where:
            i.token_hash == ^hash and e.organization_id == ^org and is_nil(e.closed_at) and
              i.starts_at > ^now,
          select: %{
            "branch_id" => e.branch_id,
            "service_id" => e.service_id,
            "performer_id" => i.performer_id,
            "starts_at" => i.starts_at
          }
        )
      )
      |> Access.found()
    else
      {:error, :not_found}
    end
  end

  defp available(actor, branch, service_id, performer_id, starts_at) do
    day = Calendar.local_date(starts_at, branch)

    with {:ok, availability} <-
           Scheduling.availability(
             actor,
             branch.organization_id,
             branch.id,
             service_id,
             day,
             performer_id
           ) do
      if slot?(availability, starts_at), do: :ok, else: {:error, :unavailable}
    end
  end

  defp slot?(availability, starts_at) do
    Enum.any?(availability.slots, &(DateTime.compare(&1.starts_at, starts_at) == :eq))
  end

  defp lock_entry(org, id) do
    Access.found(
      Repo.one(
        from(e in Entry,
          where: e.organization_id == ^org and e.id == ^id,
          lock: "FOR NO KEY UPDATE"
        )
      )
    )
  end

  defp manage(actor, org, fun) do
    Access.run_locked(actor, org, :waitlist, "FOR SHARE", fn member ->
      if member.role in [:owner, :admin], do: fun.(member), else: {:error, :forbidden}
    end)
  end

  defdelegate add_entry(actor, org, branch, customer, attrs, key),
    to: Ritmica.Scheduling.AddWaitlistEntry,
    as: :run
end
