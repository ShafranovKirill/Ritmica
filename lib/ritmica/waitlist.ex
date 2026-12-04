defmodule Ritmica.Waitlist do
  @moduledoc "Staff-managed individual waitlist. An invitation points to a slot without holding it."
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, Audit, Customers, Publication, Repo, Scheduling}
  alias Ritmica.Channels.Tokens
  alias Ritmica.Scheduling.{Calendar, Offers, Scope}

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

  def close(actor, org, id) when is_integer(id) do
    manage(actor, org, fn member ->
      with {:ok, entry} <- lock_entry(org, id),
           {:ok, _} <- Access.branch(member, entry.branch_id),
           {:ok, entry} <-
             Repo.update(change(entry, closed_at: entry.closed_at || DateTime.utc_now())),
           {:ok, _} <- Audit.record(actor, org, "wait_entry.closed", entry.id) do
        {:ok, entry}
      end
    end)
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
      with {:ok, organization} <- Access.found(Ritmica.Blocks.lock_organization(org, "FOR SHARE")),
           :ok <- Scope.allow_public(org),
           {:ok, _, _} <- Publication.current(org),
           {:ok, entry} <- lock_entry(org, entry_id),
           {:ok, branch} <- Access.branch(member, entry.branch_id),
           true <- is_nil(entry.closed_at) and entry.performer_id in [nil, performer_id],
           day = Calendar.local_date(starts_at, branch),
           true <-
             Date.compare(day, entry.from_date) != :lt and Date.compare(day, entry.to_date) != :gt,
           :ok <- available(actor, branch, entry.service_id, performer_id, starts_at),
           {:ok, public} <-
             Scheduling.public_availability(
               organization.slug,
               branch.id,
               entry.service_id,
               day,
               performer_id
             ),
           true <- slot?(public, starts_at) do
        token = Tokens.generate()

        with {:ok, invitation} <-
               Repo.insert(%Invitation{
                 entry_id: entry.id,
                 token_hash: Tokens.hash(token),
                 performer_id: performer_id,
                 starts_at: DateTime.shift_zone!(starts_at, "Etc/UTC")
               }),
             {:ok, _} <- Audit.record(actor, org, "wait_invitation.created", invitation.id) do
          {:ok, Publication.permanent_url(organization.slug) <> "?invite=" <> token}
        end
      else
        false -> {:error, :unavailable}
        error -> error
      end
    end)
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
    Access.run_locked(actor, org, :member, "FOR SHARE", fn member ->
      if member.role in [:owner, :admin], do: fun.(member), else: {:error, :forbidden}
    end)
  end
end
