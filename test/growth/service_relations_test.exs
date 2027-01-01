defmodule Ritmica.ServiceRelationsTest do
  use Ritmica.DataCase, async: false
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Campaigns, CRM, Customers, Notifications, Organizations, RelationRead, Repo}

  defmodule Local do
    def send(:sms, %{key: key}) do
      Kernel.send(self(), {:attempt, key})
      {:unknown, nil}
    end
  end

  test "a live selection changes independently of a frozen dispatch and unknown is terminal" do
    previous = Application.fetch_env(:ritmica, :notification_adapter)
    Application.put_env(:ritmica, :notification_adapter, Local)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:ritmica, :notification_adapter, value)
        :error -> Application.delete_env(:ritmica, :notification_adapter)
      end
    end)

    s = studio("frozen-campaign")
    a = s.owner.id
    o = s.org.id
    {:ok, _} = Organizations.set_blocks(s.operator.id, o, [:crm])
    {:ok, _} = Notifications.configure(a, o, :campaign, :sms, true)

    {:ok, _} =
      Customers.record_consent(a, o, s.customer.id, %{
        purpose: "marketing",
        policy_version: "1",
        granted: true
      })

    {:ok, segment} = CRM.save_segment(a, o, "New", %{"stage" => "new"})
    {:ok, id} = Campaigns.start(a, o, "one", segment.id, :sms, "Hello")
    {:ok, _} = Customers.create(a, o, s.branch.id, %{name: "Later", phone: "+79991234501"})
    row = Repo.get_by!(Campaigns.Recipient, campaign_id: id)
    outsider = Ritmica.TestFixtures.account().id

    for groups <- [[:g], [], [:g]] do
      RelationRead.during(groups, &send(self(), &1.key), fn ->
        assert {:error, _} = Campaigns.results(outsider, o, id)
        refute_received {:campaigns, :saved_audience}
        assert {:ok, %{rows: [_, _]}} = Campaigns.preview(a, o, segment.id, :sms, "Hello")
        assert :ok = Campaigns.process(o, row.id)
        assert {:ok, [%{status: :unknown}]} = Campaigns.results(a, o, id)

        if :g in groups do
          assert_received {:campaigns, :live_audience}
          assert_received {:campaigns, :saved_audience}
        else
          refute_received {:campaigns, _}
        end
      end)

      flush_keys()
    end

    assert_received {:attempt, _}
    refute_received {:attempt, _}
  end

  defp flush_keys do
    receive do
      {:campaigns, _} -> flush_keys()
    after
      0 -> :ok
    end
  end

  test "the committed recipients must match the selected customers before enqueue" do
    alias Campaigns.Relations
    assert {:error, :forbidden} = Relations.load_set(%{}, %{})

    RelationRead.during([:g], &send(self(), &1.key), fn ->
      audience = for i <- 1..1000, do: {i, nil}
      rows = for i <- 1000..1//-1, do: %{customer_id: i}
      assert :ok = Relations.dispatch_customers(1, audience, rows)
      assert_received {:campaigns, :dispatch_customers}
      assert :ok = Relations.dispatch_customers(1, [], [])

      for invalid <- [[], tl(rows), [hd(rows) | rows], [%{customer_id: 1001} | tl(rows)]] do
        assert {:error, :audience_changed} = Relations.dispatch_customers(1, audience, invalid)
      end
    end)
  end

  test "complete company history keeps the last event and rejects invalid access" do
    alias Ritmica.Audit.Relations
    assert {:error, :forbidden} = Relations.load_set(%{}, %{})

    RelationRead.during([:g], &send(self(), &1.key), fn ->
      rows = for id <- 1..2001, do: %{id: id}
      assert ^rows = Relations.organization_events(rows, 1)
      for _ <- 1..2, do: assert_received({:audit, :organization_events})
      assert [] = Relations.organization_events([], 1)
      assert_received {:audit, :organization_events}
    end)
  end

  test "every service question rejects fabricated access and preserves authorized pages" do
    for provider <- [
          Ritmica.Audit.Relations,
          Campaigns.Relations,
          Ritmica.Delivery.Relations,
          Ritmica.Network.Relations,
          Ritmica.Operations.Relations,
          Ritmica.Reports.Relations
        ] do
      assert {:error, :forbidden} = provider.read(%{}, %{})

      assert {:error, :forbidden} =
               provider.read(%{projection: make_ref()}, %{key: :invalid, operation: :invalid})

      RelationRead.during([:g], &send(self(), &1.key), fn ->
        for q <- provider.definitions().questions, Map.has_key?(q.operations, :page) do
          key = q.key

          rows =
            for id <- 1..101,
                do: %{
                  id:
                    case q.to do
                      kind when kind in [:report_board, :report_file] -> Ecto.UUID.generate()
                      :integration -> to_string(id)
                      _ -> id
                    end
                }

          assert ^rows = provider.rows(rows, key, {q.from, 1}, q.to)
          for _ <- 1..2, do: assert_received({_, ^key})
          assert [] = provider.rows([], key, {q.from, 1}, q.to)
          assert_received {_, ^key}
        end
      end)
    end
  end
end
