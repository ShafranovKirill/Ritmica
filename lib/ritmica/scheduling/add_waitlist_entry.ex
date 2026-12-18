defmodule Ritmica.Scheduling.AddWaitlistEntry do
  @moduledoc false
  alias Ritmica.{Customers, Repo, Waitlist}

  def run(_, _, _, :forbidden, _, _), do: {:error, :forbidden}

  def run(actor, org, branch, input, attrs, key) do
    save = fn ->
      Customers.with_entry_customer(actor, org, branch, input, key, fn id ->
        Waitlist.add(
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
