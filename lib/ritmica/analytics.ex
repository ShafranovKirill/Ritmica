defmodule Ritmica.Analytics do
  @moduledoc "Organization-specific attribution, Metrica conversion delivery and Direct spend."
  import Ecto.Changeset
  import Ecto.Query

  alias Ritmica.{Access, Audit, Repo, Reports}
  alias Ritmica.Analytics.{Attribution, Connection, Cost, Delivery, Import, Yandex}
  alias Ritmica.Scheduling.{Booking, Event}

  @goal_kinds ~w(confirmed completed cancelled no_show)
  @tags ~w(utm_source utm_medium utm_campaign utm_content utm_term)
  @model "tagged_campaign_first_booking"
  @max_id 9_223_372_036_854_775_807

  def configure(actor, org, attrs) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :advertising,
      fn _ ->
        current = Repo.get_by(Connection, organization_id: org, active: true)
        changeset = connection_changeset(%Connection{organization_id: org}, attrs)

        with {:ok, proposed} <- apply_action(changeset, :insert) do
          goals =
            if current && current.counter_id == proposed.counter_id &&
                 !Map.has_key?(attrs, :goals) && !Map.has_key?(attrs, "goals"),
               do: current.goals,
               else: proposed.goals

          changeset = put_change(changeset, :goals, goals)

          fields = [
            :counter_id,
            :direct_login,
            :secret_ref,
            :time_zone,
            :currency,
            :include_vat,
            :goals
          ]

          if current && Map.take(current, fields) == Map.take(%{proposed | goals: goals}, fields) do
            {:ok, current}
          else
            with {:ok, _} <- deactivate(current),
                 {:ok, connection} <- Repo.insert(changeset),
                 {:ok, _} <- Audit.record(actor, org, "analytics.configured", connection.id) do
              {:ok, connection}
            end
          end
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  defp deactivate(nil), do: {:ok, nil}
  defp deactivate(connection), do: Repo.update(change(connection, active: false))

  def save_goals(actor, org, id, goals) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :advertising,
      fn _ ->
        with {:ok, connection} <-
               Access.found(Repo.get_by(Connection, organization_id: org, id: id, active: true)),
             {:ok, connection} <- Repo.update(connection_changeset(connection, %{goals: goals})),
             {:ok, _} <- Audit.record(actor, org, "analytics.goals_saved", connection.id) do
          {:ok, connection}
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  def connections(actor, org) do
    Access.run_in_block(actor, org, :manage, :advertising, fn _ ->
      {:ok,
       Repo.all(from(c in Connection, where: c.organization_id == ^org, order_by: [desc: c.id]))}
    end)
  end

  def disconnect(actor, org, expected_id \\ nil) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :advertising,
      fn _ ->
        query = from(c in Connection, where: c.organization_id == ^org and c.active)
        query = if expected_id, do: where(query, [c], c.id == ^expected_id), else: query

        case Repo.update_all(query, set: [active: false]) do
          {0, _} when not is_nil(expected_id) -> {:error, :not_found}
          _ -> Audit.record(actor, org, "analytics.disconnected", org)
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  defp connection_changeset(connection, attrs) do
    connection
    |> cast(attrs, [
      :counter_id,
      :goals,
      :direct_login,
      :secret_ref,
      :time_zone,
      :currency,
      :include_vat
    ])
    |> cast_defaults()
    |> validate_required([:secret_ref, :time_zone, :currency, :include_vat])
    |> validate_format(:secret_ref, ~r/\A[A-Z][A-Z0-9_]{0,79}\z/)
    |> validate_format(:direct_login, ~r/\A[a-zA-Z0-9_.@-]{1,100}\z/)
    |> validate_number(:counter_id, greater_than: 0, less_than_or_equal_to: @max_id)
    |> validate_inclusion(:currency, ["RUB"])
    |> validate_inclusion(:time_zone, Tzdata.zone_list())
    |> validate_change(:goals, fn :goals, goals ->
      if Enum.all?(goals, fn {kind, goal} -> kind in @goal_kinds and safe_tag?(goal) end),
        do: [],
        else: [goals: "invalid goal map"]
    end)
    |> require_endpoint()
  end

  defp cast_defaults(changeset) do
    changeset
    |> put_change(:goals, get_field(changeset, :goals) || %{})
    |> put_change(:currency, get_field(changeset, :currency) || "RUB")
    |> put_change(:model, @model)
    |> put_change(:active, true)
  end

  defp require_endpoint(changeset) do
    case {get_field(changeset, :counter_id), get_field(changeset, :direct_login),
          get_field(changeset, :goals)} do
      {nil, nil, _} -> add_error(changeset, :counter_id, "counter or Direct login required")
      {nil, _, goals} when map_size(goals) > 0 -> add_error(changeset, :goals, "counter required")
      _ -> changeset
    end
  end

  @doc false
  def public_context(%{"metrica_enabled" => false}, _, _), do: nil

  def public_context(content, attrs, flow_context) do
    answers = Map.get(attrs, "consents", %{})
    definition = Enum.find(content["consents"], &(&1["purpose"] == "analytics"))

    if definition && is_map(answers) do
      version = definition["version"]
      previous = if flow_context && flow_context["policy_version"] == version, do: flow_context

      case Map.fetch(answers, "analytics") do
        {:ok, true} ->
          context = previous || sanitize(attrs["attribution"])
          if context, do: Map.put(context, "policy_version", version)

        :error ->
          previous

        _ ->
          nil
      end
    end
  end

  @doc false
  def pin_context(_, nil), do: nil

  def pin_context(org, context) do
    case Ritmica.Blocks.enabled?(org, :advertising) &&
           Repo.get_by(Connection, organization_id: org, active: true) do
      missing when missing in [nil, false] -> nil
      connection -> Map.put(context, "connection_id", connection.id)
    end
  end

  defp sanitize(attrs) when is_map(attrs) do
    tags = Map.take(attrs, @tags) |> Map.filter(fn {_, value} -> safe_tag?(value) end)

    values =
      %{
        "campaign_ref" => numeric_id(attrs["campaign_id"]),
        "client_id" => visitor_id(attrs["ClientID"]),
        "yclid" => visitor_id(attrs["yclid"])
      }
      |> Map.reject(fn {_, value} -> is_nil(value) end)

    if map_size(tags) + map_size(values) > 0, do: Map.put(values, "tags", tags)
  end

  defp sanitize(_), do: nil

  defp numeric_id(value) when is_integer(value) and value in 1..@max_id, do: value

  defp numeric_id(value) when is_binary(value) and byte_size(value) in 1..19 do
    case Integer.parse(value) do
      {number, ""} -> numeric_id(number)
      _ -> nil
    end
  end

  defp numeric_id(_), do: nil

  defp visitor_id(value) when is_binary(value) and byte_size(value) in 1..32 do
    if Regex.match?(~r/\A[0-9]+\z/, value), do: value
  end

  defp visitor_id(_), do: nil

  defp safe_tag?(value) when is_binary(value) and byte_size(value) in 1..80,
    do: Regex.match?(~r/\A[A-Za-z0-9_.-]+\z/, value)

  defp safe_tag?(_), do: false

  @doc false
  def capture(
        %Booking{id: id, organization_id: org, rescheduled_from_id: original, source: source},
        context
      ) do
    if original do
      case Repo.get_by(Attribution, booking_id: original, organization_id: org) do
        nil ->
          {:ok, nil}

        attribution ->
          attribution
          |> Map.from_struct()
          |> Map.drop([:__meta__])
          |> Map.put(:booking_id, id)
          |> then(&struct!(Attribution, &1))
          |> Repo.insert()
      end
    else
      case public_attribution(org, source, context) do
        %{"connection_id" => connection} = values ->
          Repo.insert(%Attribution{
            organization_id: org,
            booking_id: id,
            origin_booking_id: id,
            connection_id: connection,
            campaign_ref: values["campaign_ref"],
            client_id: values["client_id"],
            yclid: values["yclid"],
            tags: values["tags"] || %{}
          })

        _ ->
          {:ok, nil}
      end
    end
  end

  defp public_attribution(_, :staff, nil), do: nil

  defp public_attribution(org, _, %{"connection_id" => id} = context) when is_integer(id),
    do: if(Ritmica.Blocks.enabled?(org, :advertising), do: context)

  defp public_attribution(org, _, context), do: pin_context(org, context || %{})

  @doc false
  def record(%Event{kind: kind} = event)
      when kind in [:confirmed, :completed, :cancelled, :no_show] do
    query =
      from(a in Attribution,
        join: c in Connection,
        on: c.id == a.connection_id and c.organization_id == a.organization_id,
        where:
          a.booking_id == ^event.booking_id and a.organization_id == ^event.organization_id and
            c.active,
        select: {a, c}
      )

    case Repo.one(query) do
      {%Attribution{} = attribution, connection} ->
        goal? = connection.counter_id && connection.goals[Atom.to_string(kind)]
        first? = kind != :confirmed or attribution.origin_booking_id == event.booking_id

        if goal? && first? && (attribution.client_id || attribution.yclid) &&
             Ritmica.Blocks.enabled?(event.organization_id, :advertising) do
          with {:ok, delivery} <-
                 Repo.insert(%Delivery{
                   organization_id: event.organization_id,
                   event_id: event.id,
                   connection_id: connection.id,
                   status: :pending
                 }),
               {:ok, _} <-
                 event.organization_id
                 |> Ritmica.OrganizationJobs.args(:delivery_id, delivery.id)
                 |> Ritmica.Analytics.Worker.new()
                 |> Oban.insert() do
            {:ok, event}
          end
        else
          {:ok, event}
        end

      nil ->
        {:ok, event}
    end
  end

  def record(event), do: {:ok, event}

  def import_costs(actor, org, %Date{} = start, %Date{} = stop, expected_id \\ nil) do
    Access.run_in_block(
      actor,
      org,
      :manage,
      :advertising,
      fn _ ->
        with {:ok, _} <- Reports.validate_period(start, stop),
             true <- Date.diff(stop, start) < 31,
             {:ok, %Connection{direct_login: login} = connection} when is_binary(login) <-
               Access.found(Repo.get_by(Connection, organization_id: org, active: true)),
             :ok <-
               if(is_nil(expected_id) or connection.id == expected_id,
                 do: :ok,
                 else: {:error, :not_found}
               ),
             {:ok, job} <- import_request(connection, start, stop) do
          {:ok, job}
        else
          false -> {:error, :import_period_too_long}
          {:ok, _} -> {:error, :direct_not_connected}
          error -> error
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  defp import_request(connection, start, stop) do
    pending =
      Repo.get_by(Import,
        organization_id: connection.organization_id,
        connection_id: connection.id,
        status: :pending,
        starts_on: start,
        ends_on: stop
      )

    with {:ok, job} <-
           if(pending,
             do: {:ok, pending},
             else:
               Repo.insert(%Import{
                 organization_id: connection.organization_id,
                 connection_id: connection.id,
                 starts_on: start,
                 ends_on: stop,
                 status: :pending
               })
           ),
         {:ok, _} <-
           job.organization_id
           |> Ritmica.OrganizationJobs.args(:import_id, job.id)
           |> Ritmica.Analytics.Worker.new()
           |> Oban.insert() do
      {:ok, job}
    end
  end

  def activity(actor, org, connection_id) when is_integer(connection_id) do
    Access.run_in_block(actor, org, :manage, :advertising, fn _ ->
      with {:ok, _} <-
             Access.found(Repo.get_by(Connection, organization_id: org, id: connection_id)) do
        deliveries =
          Repo.all(
            from(d in Delivery,
              where: d.connection_id == ^connection_id and d.organization_id == ^org,
              order_by: [desc: d.id],
              limit: 100
            )
          )

        imports =
          Repo.all(
            from(i in Import,
              where: i.connection_id == ^connection_id and i.organization_id == ^org,
              order_by: [desc: i.id],
              limit: 100
            )
          )

        {:ok, %{deliveries: deliveries, imports: imports}}
      end
    end)
  end

  def report(actor, org, connection_id, %Date{} = start, %Date{} = stop)
      when is_integer(connection_id) do
    Access.run_in_block(actor, org, :manage, :advertising, fn _ ->
      with {:ok, days} <- Reports.validate_period(start, stop),
           {:ok, connection} <-
             Access.found(Repo.get_by(Connection, organization_id: org, id: connection_id)) do
        {:ok, campaign_report(connection, days)}
      end
    end)
  end

  def conversions(actor, org, connection_id, start, stop, before_id, direction \\ :desc)
      when direction in [:asc, :desc] do
    Access.run_in_block(actor, org, :manage, :advertising, fn _ ->
      with {:ok, days} <- Reports.validate_period(start, stop),
           {:ok, connection} <-
             Access.found(Repo.get_by(Connection, organization_id: org, id: connection_id)) do
        {left, _} = Ritmica.Scheduling.Calendar.bounds(days.first, connection)
        {_, right} = Ritmica.Scheduling.Calendar.bounds(days.last, connection)
        kinds = [:confirmed, :completed, :no_show, :cancelled]

        query =
          from(a in Attribution,
            join: e in Event,
            on: e.booking_id == a.booking_id and e.organization_id == a.organization_id,
            left_join: d in Delivery,
            on:
              d.event_id == e.id and d.connection_id == a.connection_id and
                d.organization_id == a.organization_id,
            where:
              a.organization_id == ^org and a.connection_id == ^connection_id and
                e.kind in ^kinds and e.inserted_at >= ^left and e.inserted_at < ^right,
            order_by: [{^direction, e.id}],
            limit: 101,
            select: %{
              id: e.id,
              booking_id: e.booking_id,
              kind: e.kind,
              date: e.inserted_at,
              status: d.status,
              campaign_id: a.campaign_ref,
              tags: a.tags
            }
          )

        query =
          case {direction, before_id} do
            {_, nil} -> query
            {:desc, cursor} -> where(query, [_, e], e.id < ^cursor)
            {:asc, cursor} -> where(query, [_, e], e.id > ^cursor)
          end

        rows = Repo.all(query)
        entries = Enum.take(rows, 100)
        {:ok, %{rows: entries, next: if(length(rows) > 100, do: List.last(entries).id)}}
      end
    end)
  end

  defp campaign_report(connection, days) do
    {left, _} = Ritmica.Scheduling.Calendar.bounds(days.first, connection)
    {_, right} = Ritmica.Scheduling.Calendar.bounds(days.last, connection)

    roots =
      from(a in Attribution,
        join: e in Event,
        on: e.booking_id == a.origin_booking_id and e.organization_id == a.organization_id,
        where:
          a.connection_id == ^connection.id and a.organization_id == ^connection.organization_id and
            a.booking_id == a.origin_booking_id and e.kind == :confirmed and
            e.inserted_at >= ^left and e.inserted_at < ^right,
        select: %{booking_id: a.booking_id, campaign_ref: a.campaign_ref, tags: a.tags}
      )

    costs =
      Repo.all(
        from(c in Cost,
          where:
            c.connection_id == ^connection.id and
              c.organization_id == ^connection.organization_id and c.day >= ^days.first and
              c.day <= ^days.last,
          group_by: c.campaign_ref,
          select: {c.campaign_ref, sum(c.amount_minor)}
        )
      )
      |> Map.new(fn {id, amount} -> {id, Reports.minor_integer(amount)} end)

    acquired =
      Repo.all(
        from(a in subquery(roots),
          group_by: a.campaign_ref,
          select: {a.campaign_ref, count(a.booking_id, :distinct)}
        )
      )
      |> Map.new()

    rows =
      for campaign <- Enum.uniq(Map.keys(costs) ++ Map.keys(acquired)) |> Enum.sort() do
        cohort =
          if is_nil(campaign),
            do: from(a in subquery(roots), where: is_nil(a.campaign_ref)),
            else: from(a in subquery(roots), where: a.campaign_ref == ^campaign)

        bookings =
          from(a in Attribution,
            join: root in subquery(cohort),
            on: a.origin_booking_id == root.booking_id,
            join: b in Booking,
            on: b.id == a.booking_id and b.organization_id == a.organization_id,
            where:
              a.connection_id == ^connection.id and
                a.organization_id == ^connection.organization_id
          )

        attended =
          Repo.one(
            from([_, _, b] in bookings,
              where: b.status == :completed,
              select: count(b.id, :distinct)
            )
          )

        revenue = Reports.revenue(from([_, _, b] in bookings, distinct: true, select: b.id))
        count = Map.get(acquired, campaign, 0)
        spend = Map.get(costs, campaign)
        net = get_in(revenue, [connection.currency, :net_minor]) || 0

        %{
          campaign_id: campaign,
          campaign_name: campaign_name(connection.id, campaign),
          confirmed: count,
          attended: attended,
          spend_minor: spend,
          revenue: revenue,
          cpa_minor: spend && Reports.ratio(spend, count),
          roas: spend && Reports.ratio(net, spend)
        }
      end

    sources =
      Repo.all(
        from(a in subquery(roots),
          group_by: [a.campaign_ref, a.tags],
          order_by: [a.campaign_ref, a.tags],
          select: %{
            campaign_id: a.campaign_ref,
            tags: a.tags,
            confirmed: count(a.booking_id, :distinct)
          }
        )
      )

    %{
      model: connection.model,
      currency: connection.currency,
      include_vat: connection.include_vat,
      time_zone: connection.time_zone,
      campaigns: rows,
      sources: sources
    }
  end

  defp campaign_name(_, nil), do: nil

  defp campaign_name(connection_id, campaign) do
    Repo.one(
      from(c in Cost,
        where: c.connection_id == ^connection_id and c.campaign_ref == ^campaign,
        order_by: [desc: c.day],
        limit: 1,
        select: c.campaign_name
      )
    )
  end

  @doc false
  def adapter, do: Application.get_env(:ritmica, :analytics_adapter, Yandex)
end
