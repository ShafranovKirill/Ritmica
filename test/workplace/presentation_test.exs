defmodule RitmicaWeb.PresentationTest do
  use ExUnit.Case, async: true
  alias RitmicaWeb.{NavigationItems, Values}

  test "navigation items have localized labels and a stable icon" do
    for key <- NavigationItems.keys() do
      label = NavigationItems.label(key)
      assert String.trim(label) != ""
      assert NavigationItems.icon(key) != ""

      Gettext.with_locale(Ritmica.Gettext, "en", fn ->
        translated = NavigationItems.label(key)
        assert String.trim(translated) != ""
        refute translated =~ ~r/\p{Cyrillic}/u, "Missing English navigation label for #{key}"
      end)
    end
  end

  test "minor units survive form boundaries without floating point" do
    for n <- [0, 1, 10, 100, 999_999_999_999], sep <- [".", ","] do
      assert Values.amount_minor(Values.decimal(n, sep)) == n
    end

    n = 9_223_372_036_854_775_807
    assert Values.catalog_minor(Values.decimal(n)) == n
    assert Values.decimal(-1) == "-0.01"
    assert Values.booking_price(-100_001, "USD") == "−1 000,01 USD"
    assert Values.booking_price(0, "RUB") == "0 ₽"

    for raw <- ["-1", "1.001", "10000000000", "1e2", ""] do
      assert is_nil(Values.amount_minor(raw))
    end
  end

  test "local date, duration, count and already scoped contact" do
    assert Values.local(~U[2026-12-31 21:00:00Z], "Europe/Moscow") == "01.01.2027 00:00"
    assert Values.initials("  анна   мирова ") == "АМ"
    assert Values.phone(nil) == nil
    assert Values.plural(112, [:one, :few, :many]) == :many
    assert Values.duration(61) == "1 ч 1 мин"
  end

  test "same-time sources, local midnight and unavailable actors" do
    alias RitmicaWeb.History
    alias RitmicaWeb.OperationsLive.AuditCatalog

    row = %{
      date: ~U[2026-12-31 21:00:00Z],
      id: 1,
      source: "visit",
      initiator: "system",
      actor: "Last editor"
    }

    rows = [row, %{row | source: "audit"}, %{row | id: 2, date: DateTime.add(row.date, -1)}]

    render = fn rows ->
      Phoenix.LiveViewTest.rendered_to_string(
        History.events(%{
          __changed__: nil,
          id: "event",
          rows: rows,
          zone: "Europe/Moscow",
          title: & &1.source,
          detail: [],
          continuation: [],
          authors: %{},
          empty: nil
        })
      )
    end

    html = render.(rows)
    assert html =~ "01.01.2027"
    assert html =~ "31.12.2026"
    assert html =~ "Система"
    refute html =~ "Last editor"
    assert html =~ ~r/event-visit-1.*event-audit-1.*event-visit-2/s

    assert render.([%{id: 3, inserted_at: row.date, actor_id: 17, source: "ledger"}]) =~
             "Сотрудник №17"

    assert render.([%{id: 4, inserted_at: row.date, actor_id: nil, source: "ledger"}]) =~
             "Система"

    assert Values.signed_amount(0, "EUR") == "0 EUR"
    assert Values.signed_amount(-1, "EUR") == "−0,01 EUR"
    assert Values.signed_amount(1, "EUR") == "+0,01 EUR"

    assert Gettext.with_locale(Ritmica.Gettext, "en", fn -> Values.duration(61) end) ==
             "1 h 1 min"

    entry = %{
      operation: "update",
      changes: Map.new(~w(body phone email comment password_hash), &{&1, %{"after" => "secret"}})
    }

    assert [] == AuditCatalog.transitions(entry, %{})
    assert [] == AuditCatalog.applied(entry, %{})
    change = %{entry | changes: %{"price_minor" => %{"before" => 0, "after" => nil}}}
    assert [{"Цена", "0.00", "Очищено"}] == AuditCatalog.transitions(change, %{})
  end
end
