defmodule Ritmica.HistoryAuthors do
  @moduledoc "Resolve authors only for the authorized page and its organization."
  import Ecto.Query
  alias Ritmica.Customers.Sources.{Membership, Account}

  def names(member, rows) do
    ids = for %{actor_id: id} <- rows, is_integer(id), do: id

    if ids == [] do
      %{}
    else
      Ritmica.Repo.all(
        from(m in Membership,
          join: a in Account,
          on: a.id == m.account_id,
          where: m.organization_id == ^member.organization_id and m.account_id in ^ids,
          select: {a.id, a.name}
        )
      )
      |> Map.new()
    end
  end
end
