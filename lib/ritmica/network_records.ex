defmodule Ritmica.NetworkRecords do
  @moduledoc "Read-only network registers over the original visits and branch customer records."

  import Ecto.Query

  alias Ritmica.{Access, Audit, Customers, Repo}
  alias Ritmica.Scheduling.Directory.Customer
  alias Ritmica.DataExchange.{Policy, Spreadsheet}
  alias Ritmica.Scheduling.{Booking, Calendar, Journal}
  alias Ritmica.Scheduling.Directory.Space

  @page_size Ritmica.ListPage.size()
  @export_limit 1000
  @statuses Map.new(Booking.statuses(), &{Atom.to_string(&1), &1})

  def statuses, do: Booking.statuses()
  def export_limit, do: @export_limit

  def filter_keys(:records), do: ~w(location starts_on ends_on status service sort size)
  def filter_keys(:customers), do: ~w(location customer_name customer_phone sort size)
  def filter_keys(:customer_history), do: ~w(location starts_on ends_on status service sort size)

  def permission(:records), do: :network_records
  def permission(kind) when kind in [:customers, :customer_history], do: :network_customers

  def list(actor, org, kind, params) do
    Access.run(actor, org, permission(kind), fn member ->
      with {:ok, page} <- positive_integer(Map.get(params, "page", "1")),
           {:ok, size} <- page_size(params["size"]),
           {:ok, query} <- filtered_query(member, kind, params) do
        total = Repo.aggregate(query, :count)
        pages = max(1, div(total + size - 1, size))
        page = min(page, pages)

        rows =
          query
          |> ordered(member, kind, params["sort"])
          |> limit(^size)
          |> offset(^((page - 1) * size))
          |> Repo.all()

        Ritmica.Network.Relations.verify(rows, kind, org)
        {:ok, %{total: total, rows: rows, page: page, pages: pages, size: size}}
      end
    end)
  end

  def export(actor, org, kind, params) do
    Access.run(actor, org, permission(kind), fn member ->
      with true <- Ritmica.Permissions.available?(member, :exchange) || {:error, :forbidden},
           :ok <- Policy.authorize_kind(member, exchange_kind(kind)),
           {:ok, query} <- filtered_query(member, kind, params),
           rows =
             query
             |> ordered(member, kind, params["sort"])
             |> limit(@export_limit + 1)
             |> Repo.all(),
           true <- length(rows) <= @export_limit,
           _ = Ritmica.Network.Relations.verify(rows, kind, org),
           filename = "network-#{kind}.xlsx",
           {:ok, bytes} <-
             Spreadsheet.write(filename, [columns(kind) | Enum.map(rows, &cells(kind, &1))]),
           {:ok, _} <- Audit.record(actor, org, "network.#{kind}_exported", org) do
        {:ok, %{name: filename, bytes: bytes}}
      else
        false -> {:error, :export_too_large}
        error -> error
      end
    end)
  end

  defp exchange_kind(:records), do: :bookings
  defp exchange_kind(:customers), do: :customers

  defp filtered_query(member, kind, params) do
    with true <- params["sort"] in sort_values(kind) || {:error, :invalid_filters},
         {:ok, location} <- location(member, Map.get(params, "location", "")) do
      filter(member, location, kind, params)
    end
  end

  defp location(_member, ""), do: {:ok, nil}

  defp location(member, raw) do
    with {:ok, id} <- positive_integer(raw), do: Access.branch(member, id)
  end

  defp at_location(query, nil), do: query
  defp at_location(query, location), do: where(query, [record], record.branch_id == ^location.id)

  defp filter(member, location, :customers, params) do
    base = Customers.scoped_customers(member)

    query =
      if location, do: at_location(base, location), else: where(base, [c], c.id == c.person_id)

    with {:ok, query} <- optional_customer_filter(query, member, :name, params["customer_name"]) do
      optional_customer_filter(query, member, :phone, params["customer_phone"])
    end
  end

  defp filter(member, location, :customer_history, params) do
    with {:ok, id} <- positive_integer(params["customer"]),
         {:ok, source} <- Customers.scoped_customer(member, id) do
      customer_ids = Customers.person_ids(member.organization_id, source.id)

      query =
        member
        |> Journal.scoped_bookings()
        |> at_location(location)
        |> where([b], b.customer_id in subquery(customer_ids))

      visit_filters(query, member, location, params)
    end
  end

  defp filter(member, location, :records, params) do
    query = member |> Journal.scoped_bookings() |> at_location(location)

    visit_filters(query, member, location, params)
  end

  defp visit_filters(query, member, location, params) do
    with {:ok, query} <- status_filter(query, Map.get(params, "status", "")),
         {:ok, query} <- service_filter(query, params["service"]) do
      visit_period(query, member, location, params)
    end
  end

  defp service_filter(query, value) when value in [nil, ""], do: {:ok, query}

  defp service_filter(query, value) when is_binary(value) and byte_size(value) <= 640 do
    {:ok, where(query, [b], fragment("?->>'service_name'", b.terms) == ^value)}
  end

  defp service_filter(_, _), do: {:error, :invalid_filters}

  def service_names(actor, org, kind \\ :records) when kind in [:records, :customer_history] do
    Access.run(actor, org, permission(kind), fn member ->
      names =
        from(b in Journal.scoped_bookings(member),
          distinct: true,
          where: not is_nil(fragment("?->>'service_name'", b.terms)),
          select: fragment("?->>'service_name'", b.terms),
          order_by: fragment("?->>'service_name'", b.terms)
        )
        |> Repo.all()

      {:ok, names}
    end)
  end

  defp page_size(nil), do: {:ok, @page_size}

  defp page_size(size) when size in ["10", "25", "30", "50", "100"],
    do: {:ok, String.to_integer(size)}

  defp page_size(_), do: {:error, :invalid_filters}

  defp sort_values(:customers), do: [nil, "", "newest", "customer", "branch"]

  defp sort_values(_),
    do: [nil, "", "newest", "oldest", "branch", "service", "customer", "status"]

  defp ordered(query, member, kind, sort) do
    rows = from(r in subquery(projection(query, member, kind)))

    case {kind, sort} do
      {:customers, "branch"} ->
        order_by(rows, [r], asc: r.branch, asc: r.customer, asc: r.id)

      {:customers, "customer"} ->
        order_by(rows, [r], asc: r.customer, asc: r.id)

      {:customers, _} ->
        order_by(rows, [r], desc: r.id)

      {_, "oldest"} ->
        order_by(rows, [r], asc: r.starts_at, asc: r.id)

      {_, "status"} ->
        order_by(rows, [r],
          asc:
            fragment(
              "CASE ? WHEN 'confirmed' THEN 0 WHEN 'completed' THEN 1 WHEN 'no_show' THEN 2 ELSE 3 END",
              r.status
            ),
          desc: r.starts_at,
          desc: r.id
        )

      {_, key} when key in ["branch", "service", "customer"] ->
        field =
          Map.fetch!(%{"branch" => :branch, "service" => :service, "customer" => :customer}, key)

        order_by(rows, [r], asc: field(r, ^field), desc: r.starts_at, desc: r.id)

      _ ->
        order_by(rows, [r], desc: r.starts_at, desc: r.id)
    end
  end

  defp visit_period(query, member, location, params) do
    date_filter(
      query,
      member,
      location,
      Map.get(params, "starts_on", ""),
      Map.get(params, "ends_on", "")
    )
  end

  defp optional_customer_filter(query, _member, _kind, value) when value in [nil, ""],
    do: {:ok, query}

  defp optional_customer_filter(query, member, kind, value)
       when is_binary(value) and byte_size(value) <= 640 do
    Customers.customer_filter(query, member, {kind, value})
  end

  defp optional_customer_filter(_, _, _, _), do: {:error, :invalid_filters}

  defp status_filter(query, ""), do: {:ok, query}

  defp status_filter(query, value) do
    case Map.fetch(@statuses, value) do
      {:ok, status} -> {:ok, where(query, [b], b.status == ^status)}
      :error -> {:error, :invalid_filters}
    end
  end

  defp date_filter(query, _member, _location, "", ""), do: {:ok, query}

  defp date_filter(query, member, location, starts_on, ends_on) do
    with {:ok, from} <- parse_date(starts_on),
         {:ok, until} <- parse_date(ends_on),
         true <- Date.diff(until, from) in 0..365 do
      # Branch-local UTC bounds allow PostgreSQL to use the existing branch and start-time index.
      window =
        member
        |> date_locations(location)
        |> Enum.reduce(dynamic(false), fn branch, window ->
          {starts_at, _} = Calendar.bounds(from, branch)
          {ends_at, _} = Calendar.bounds(Date.add(until, 1), branch)

          dynamic(
            [b],
            ^window or
              (b.branch_id == ^branch.id and b.starts_at >= ^starts_at and b.starts_at < ^ends_at)
          )
        end)

      {:ok, where(query, ^window)}
    else
      _ -> {:error, :invalid_filters}
    end
  end

  defp date_locations(member, nil) do
    member
    |> Access.branches()
    |> select([b], %{id: b.id, time_zone: b.time_zone})
    |> Repo.all()
  end

  defp date_locations(_member, location), do: [location]

  defp parse_date(value) when is_binary(value) and byte_size(value) == 10 do
    case Date.from_iso8601(value) do
      {:ok, %Date{year: year}} = date when year in 1..9998 -> date
      _ -> {:error, :invalid_filters}
    end
  end

  defp parse_date(_), do: {:error, :invalid_filters}

  defp projection(query, _member, kind) when kind in [:records, :customer_history] do
    from([b, session] in query,
      join: branch in subquery(Ritmica.Organizations.Directory.branch_directory()),
      on: branch.organization_id == b.organization_id and branch.id == b.branch_id,
      join: c in Customer,
      on: c.organization_id == b.organization_id and c.id == b.customer_id,
      left_join: space in Space,
      on:
        space.id == coalesce(session.space_id, b.space_id) and
          space.branch_id == b.branch_id and space.organization_id == b.organization_id,
      select: %{
        id: b.id,
        branch_id: b.branch_id,
        branch: branch.name,
        space: space.name,
        time_zone: branch.time_zone,
        customer_id: c.id,
        customer_branch_id: c.branch_id,
        customer: c.name,
        service_id: b.service_id,
        service: fragment("?->>'service_name'", b.terms),
        starts_at: b.starts_at,
        status: b.status
      }
    )
  end

  defp projection(query, member, :customers) do
    links =
      from(l in Customers.scoped_customers(member),
        join: b in subquery(Ritmica.Organizations.Directory.branch_directory()),
        on: b.organization_id == l.organization_id and b.id == l.branch_id,
        group_by: l.person_id,
        select: %{
          id: l.person_id,
          names: fragment("string_agg(?, ', ' ORDER BY ?)", b.name, b.id),
          ids: fragment("string_agg(?::text, ',' ORDER BY ?)", b.id, b.id)
        }
      )

    results =
      from([c] in query,
        join: branch in subquery(links),
        on: branch.id == c.person_id,
        select: %{
          id: c.person_id,
          branch_id: c.branch_id,
          branch_ids: branch.ids,
          branch: branch.names,
          customer_id: c.id,
          customer_branch_id: c.branch_id,
          customer: c.name,
          phone: nil
        }
      )

    if Access.contacts?(member),
      do: select_merge(results, [c], %{phone: c.phone}),
      else: results
  end

  defp columns(:records),
    do:
      ~w(booking_id branch_id branch customer service starts_at_local time_zone status) ++
        ["Пространство"]

  defp columns(:customers), do: ~w(customer_id branch_id branch customer phone)

  defp cells(:records, row) do
    [
      to_string(row.id),
      to_string(row.branch_id),
      row.branch,
      row.customer,
      row.service || "",
      row.starts_at |> DateTime.shift_zone!(row.time_zone) |> DateTime.to_iso8601(),
      row.time_zone,
      Atom.to_string(row.status),
      row.space || "Не указано"
    ]
  end

  defp cells(:customers, row),
    do: [to_string(row.id), row.branch_ids, row.branch, row.customer, row.phone || ""]

  defp positive_integer(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_filters}
    end
  end

  defp positive_integer(_), do: {:error, :invalid_filters}
end
