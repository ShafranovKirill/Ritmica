defmodule Ritmica.CRM.AudienceFilters do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Blocks, Permissions, VisitFacts}

  alias Ritmica.CRM.Sources.Pass

  def purchase_allowed?(member, "pass_status"),
    do:
      Permissions.available?(member, :finance) and
        Blocks.enabled?(member.organization_id, :passes_and_gift_cards)

  def purchase_allowed?(member, "turnover"),
    do:
      Permissions.available?(member, :finance) and
        Blocks.enabled?(member.organization_id, :payments)

  def apply(query, member, "pass_status", value) when value in ~w(active ended never) do
    if purchase_allowed?(member, "pass_status") do
      {:ok, pass_filter(query, value, DateTime.utc_now())}
    else
      {:error, :forbidden}
    end
  end

  def apply(
        query,
        member,
        "turnover",
        %{"currency" => cur, "min_minor" => lo, "max_minor" => hi} = bounds
      )
      when map_size(bounds) == 3 and is_binary(cur) and is_integer(lo) and is_integer(hi) and
             lo <= hi and lo >= -9_223_372_036_854_775_808 and hi <= 9_223_372_036_854_775_807 do
    cond do
      not Regex.match?(~r/\A[A-Z]{3}\z/, cur) ->
        {:error, :invalid_criteria}

      not purchase_allowed?(member, "turnover") ->
        {:error, :forbidden}

      true ->
        total = Ritmica.Payments.Revenue.audience_turnover(member, cur)

        {:ok,
         where(
           query,
           [c],
           coalesce(subquery(total), 0) >= ^lo and coalesce(subquery(total), 0) <= ^hi
         )}
    end
  end

  def apply(query, member, bound, value)
      when bound in ~w(last_visit_from last_visit_until) and is_binary(value) do
    with {:ok, date} <- Date.from_iso8601(value) do
      last =
        from(b in VisitFacts.attended(VisitFacts.scoped_bookings(member)),
          join: branch in Ritmica.CRM.Sources.Branch,
          on: branch.id == b.branch_id,
          where: b.customer_id == parent_as(:audience).id,
          order_by: [desc: b.starts_at, desc: b.id],
          limit: 1,
          select:
            type(
              fragment("timezone(?, ? AT TIME ZONE 'UTC')::date", branch.time_zone, b.starts_at),
              :date
            )
        )

      if bound == "last_visit_from",
        do: {:ok, where(query, subquery(last) >= ^date)},
        else: {:ok, where(query, subquery(last) <= ^date)}
    else
      _ -> {:error, :invalid_criteria}
    end
  end

  def apply(query, _, "marketing_consent", true) do
    {:ok, Ritmica.Customers.with_marketing_consent(query)}
  end

  def apply(query, member, "visit_state", state)
      when state in ~w(never once repeat upcoming no_upcoming) do
    bookings =
      from(b in VisitFacts.scoped_bookings(member),
        where: b.customer_id == parent_as(:audience).id
      )

    now = DateTime.utc_now()

    upcoming =
      from(b in bookings,
        where: b.starts_at > ^now and b.status == :confirmed and b.attendance != :arrived
      )

    visits = from(b in VisitFacts.attended(bookings), select: count(b.id))

    result =
      case state do
        "never" -> where(query, not exists(subquery(VisitFacts.attended(bookings))))
        "once" -> where(query, subquery(visits) == 1)
        "repeat" -> where(query, subquery(visits) >= 2)
        "upcoming" -> where(query, exists(subquery(upcoming)))
        "no_upcoming" -> where(query, not exists(subquery(upcoming)))
      end

    {:ok, result}
  end

  def apply(query, member, "inactive_days", days) when is_integer(days) and days in 1..3650 do
    cutoff = DateTime.add(DateTime.utc_now(), -days, :day)

    last =
      from(b in VisitFacts.attended(VisitFacts.scoped_bookings(member)),
        where: b.customer_id == parent_as(:audience).id,
        select: max(b.starts_at)
      )

    {:ok, where(query, subquery(last) <= ^cutoff)}
  end

  def apply(_, _, _, _), do: {:error, :invalid_criteria}

  @doc false
  def pass_filter(query, value, now) do
    issued =
      from(p in Pass,
        where:
          p.organization_id == parent_as(:audience).organization_id and
            p.customer_id == parent_as(:audience).id
      )

    active =
      from(p in issued, where: p.available > 0 and (is_nil(p.expires_at) or p.expires_at > ^now))

    case value do
      "active" -> where(query, exists(subquery(active)))
      "ended" -> where(query, exists(subquery(issued)) and not exists(subquery(active)))
      "never" -> where(query, not exists(subquery(issued)))
    end
  end
end
