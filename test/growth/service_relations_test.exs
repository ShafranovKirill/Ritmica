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
        for q <- provider.definitions().questions do
          key = q.key

          rows =
            for id <- 1..101,
                do: %{
                  id:
                    case q.to do
                      :report_board -> Ecto.UUID.generate()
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
