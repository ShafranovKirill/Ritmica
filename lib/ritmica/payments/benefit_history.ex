defmodule Ritmica.Payments.BenefitHistory do
  @moduledoc "Entry projection inside the authorized product read transaction."
  import Ecto.Query
  alias Ritmica.{ListPage, Repo, Scheduling.Journal}

  def load(member, query, request) do
    {entries, info} =
      case request do
        :all ->
          {Repo.all(order_by(query, [e], asc: e.id)), %{}}

        {:page, n} ->
          page = ListPage.read(order_by(query, [e], desc: e.id), n)
          Map.pop!(page, :rows)
      end

    info =
      if request == :all,
        do: info,
        else: Map.put(info, :authors, Ritmica.HistoryAuthors.names(member, entries))

    Map.merge(info, %{
      entries: entries,
      booking_branches: Journal.benefit_booking_branches(member, entries)
    })
  end
end
