defmodule Ritmica.SearchPlans do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{CRM, QueryProbe}

  @tag timeout: 180_000
  test "compare authorized CRM SQL on identical rows inside the sandbox" do
    s = studio("plans")
    o = s.org.id
    b = s.branch.id
    {:ok, _} = Ritmica.Organizations.set_blocks(s.operator.id, o, [:crm])

    Repo.query!(
      "INSERT INTO customers (organization_id,branch_id,name,inserted_at,updated_at) SELECT $1,$2,case when i%1000=0 then 'Йога %_\\' else 'Клиент '||i end,now(),now() FROM generate_series(1,10000) i",
      [o, b]
    )

    Repo.query!("ANALYZE customers")

    for screen <- [:crm, :customers],
        term <- ["", "к", "Кл", "Клиент", "йога", "йога", "%", "_", "\\", "нет"] do
      filter = if term == "", do: %{"branch_id" => b}, else: %{"branch_id" => b, "name" => term}

      {{:ok, _}, _, qs} =
        QueryProbe.capture(
          fn ->
            case screen do
              :crm -> CRM.search_page(s.owner.id, o, filter, 0, :name)
              :customers -> Ritmica.Customers.search(s.owner.id, o, b, {:name, term}, 30, 0, :id)
            end
          end,
          self()
        )

      q = Enum.find(qs, &(QueryProbe.source(&1) == "customers"))

      pattern =
        "%" <>
          (term
           |> String.replace("\\", "\\\\")
           |> String.replace("%", "\\%")
           |> String.replace("_", "\\_")) <> "%"

      sql =
        Regex.replace(
          ~r/strpos\(lower\(([^)]+)\), lower\(([^)]+)\)\) > 0/,
          q.sql,
          "\\1 ILIKE \\2"
        )

      assert (screen == :crm and term == "") or sql != q.sql
      alt = %{q | sql: sql, params: Enum.map(q.params, &if(&1 == term, do: pattern, else: &1))}
      compare(q, alt, screen, term)
    end
  end

  test "compare normalized telephone and leading plus removal for a paged series" do
    s = studio("plans-phone")
    a = s.owner.id
    o = s.org.id
    b = s.branch.id

    {:ok, _} =
      Ritmica.Organizations.set_blocks(s.operator.id, o, [:group_classes, :online_booking])

    trainer = performer(s)
    shift(s, trainer)
    %{sessions: [session]} = series(s, trainer, [moment(s, ~T[10:00:00])])

    {:ok, [_]} =
      Ritmica.Bookings.book(a, o, "plan-guest", s.customer.id, [
        %{branch_id: b, session_id: session.id}
      ])

    for term <- ["8999", "12345", "+7 (999) 123-45-67", "+44"] do
      {{:ok, _}, _, queries} =
        QueryProbe.capture(
          fn ->
            Ritmica.Scheduling.group_schedules(a, o, b, %{search: term}, :group, {:page, 1})
          end,
          self()
        )

      q = Enum.find(queries, &String.contains?(&1.sql, "regexp_replace"))

      sql =
        Regex.replace(~r/regexp_replace\(([^,]+), '[^']+', '', 'g'\)/, q.sql, "substr(\\1, 2)")

      assert q.sql != sql
      compare(q, %{q | sql: sql}, :series, term)
    end
  end

  defp compare(q, alt, screen, term) do
    assert Repo.query!(q.sql, q.params).rows == Repo.query!(alt.sql, alt.params).rows

    samples =
      for i <- 1..30, variant <- if(rem(i, 2) == 0, do: [q, alt], else: [alt, q]) do
        [[[plan]]] =
          Repo.query!("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " <> variant.sql, variant.params).rows

        {variant.sql, plan}
      end

    for query <- [q, alt] |> Enum.uniq() do
      plans = for {sql, p} <- samples, sql == query.sql, do: p
      p = Enum.at(Enum.sort_by(plans, & &1["Execution Time"]), ceil(length(plans) * 0.95) - 1)
      plan = p["Plan"]

      IO.puts(
        "#{screen} #{inspect(term)} #{if query == q, do: "original", else: "alternative"} #{p["Execution Time"]} #{plan["Shared Hit Blocks"]} #{plan["Shared Read Blocks"]} #{plan["Actual Rows"]} #{shape(plan)}"
      )
    end
  end

  defp shape(plan) do
    Enum.join(
      [plan["Node Type"], plan["Relation Name"] || ""] ++ Enum.map(plan["Plans"] || [], &shape/1),
      " "
    )
  end
end
