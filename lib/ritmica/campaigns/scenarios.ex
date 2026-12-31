defmodule Ritmica.Campaigns.Scenarios do
  @moduledoc "Daily conditions are checked both when building and delivering a run."
  import Ecto.Query
  alias Ritmica.CRM.{AudienceFilters, Lifecycle, Sources.Pass}

  def today, do: DateTime.now!("Europe/Moscow") |> DateTime.to_date()

  def due(query, _, nil, _), do: {:ok, query}

  def due(query, _, "birthday", day) do
    {:ok,
     where(
       query,
       [c],
       fragment("to_char(?, 'MM-DD') = ?", c.birth_date, ^Calendar.strftime(day, "%m-%d"))
     )}
  end

  def due(query, member, "expiry", day) do
    if AudienceFilters.purchase_allowed?(member, "pass_status") do
      expiring =
        from(p in Pass,
          where:
            p.organization_id == ^member.organization_id and p.available > 0 and
              fragment("timezone('Europe/Moscow', ? AT TIME ZONE 'UTC')::date", p.expires_at) ==
                ^Date.add(day, 3),
          select: p.customer_id
        )

      {:ok, where(query, [c], c.id in subquery(expiring))}
    else
      {:error, :forbidden}
    end
  end

  def due(query, member, scenario, day) when scenario in ["return", "first"] do
    offset = if scenario == "first", do: 1, else: 31

    dates =
      from(s in subquery(Lifecycle.query(member, DateTime.utc_now())),
        where:
          fragment("timezone('Europe/Moscow', ? AT TIME ZONE 'UTC')::date", s.last) ==
            ^Date.add(day, -offset),
        select: s.id
      )

    matches =
      if scenario == "first",
        do: where(dates, [s], s.visits == 1),
        else: where(dates, [s], is_nil(s.upcoming))

    {:ok, where(query, [c], c.id in subquery(matches))}
  end

  def due(_, _, _, _), do: {:error, :invalid_campaign}
end
