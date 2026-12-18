defmodule Ritmica.Scheduling.AddWaitlistEntry do
  @moduledoc false
  import Ecto.Changeset
  import Ritmica.Waitlist.Access, only: [manage: 3]
  alias Ritmica.{Access, Audit, Customers, Repo}
  alias Ritmica.Scheduling.Offers
  alias Ritmica.Waitlist.Entry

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
        Ritmica.Command.run(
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

  def run(_, _, _, :forbidden, _, _), do: {:error, :forbidden}

  def run(actor, org, branch, input, attrs, key) do
    save = fn ->
      Customers.with_entry_customer(actor, org, branch, input, key, fn id ->
        add(
          actor,
          org,
          Map.merge(attrs, %{"customer_id" => id, "branch_id" => branch}),
          key
        )
      end)
    end

    case input do
      {:new, _} ->
        Repo.transaction(fn ->
          case save.() do
            {:ok, entry} -> entry
            {:error, reason} -> Repo.rollback(reason)
          end
        end)

      _ ->
        save.()
    end
  end
end
