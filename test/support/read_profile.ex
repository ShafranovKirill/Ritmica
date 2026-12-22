defmodule Ritmica.ReadProfile do
  @moduledoc "Shared synthetic schedule for SQL regression tests and the isolated load run."
  import Ritmica.SchedulingFixtures
  alias Ritmica.{Bookings, Organizations, Publication, Repo, Scheduling}

  def publish(s) do
    a = s.owner.id
    o = s.org.id
    {:ok, _} = Publication.save_draft(a, o, %{})

    {:ok, address} =
      Ritmica.SiteAddresses.claim(s.operator.id, o, :custom, "#{s.org.slug}.example.test")

    {:ok, _} = Ritmica.SiteAddresses.verify(s.operator.id, o, address.id)
    {:ok, _} = Ritmica.SiteAddresses.set_primary(s.operator.id, o, address.id)
    {:ok, primary} = Publication.preview(a, o)
    {:ok, _} = Publication.mark_ready(a, o, primary.revision)
    {:ok, _} = Publication.publish(s.operator.id, o, primary.revision, "primary")

    {:ok, page} =
      Publication.create_form(a, o, %{"name" => "Day", "slug" => "day", "type" => "custom"})

    {:ok, draft} =
      Publication.save_draft(
        a,
        o,
        page.id,
        %{"individual" => Publication.IndividualScenario.defaults()},
        page.revision
      )

    {:ok, _} = Publication.mark_ready(a, o, page.id, draft.revision, nil)
    {:ok, _} = Publication.publish(s.operator.id, o, page.id, draft.revision, "day")
  end

  def path(s, filter) do
    query =
      URI.encode_query(
        Map.merge(%{branch_id: s.branch.id, service_id: s.service.id, date: s.day}, filter)
      )

    "/public/#{s.org.slug}/f/day/availability?" <> query
  end

  def managed(mode, slug \\ nil) do
    setup_studio(provisioned_studio(slug || "audit-#{mode}", mode))
  end

  def setup_studio(s) do
    public!(s)

    Repo.get!(Organizations.OwnerSetup, s.org.id)
    |> Ecto.Changeset.change(setup_owner_id: s.owner.id, setup_step: :complete)
    |> Repo.update!()

    {:ok, _} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        address: "Тестовая 1",
        opening_hours: %{
          "days" => Enum.map(1..7, &to_string/1),
          "from" => "08:00",
          "to" => "22:00"
        }
      })

    {:ok, _} =
      Organizations.set_blocks(s.operator.id, s.org.id, [
        :online_booking,
        :group_classes,
        :payments,
        :passes_and_gift_cards,
        :crm
      ])

    s
  end

  def populate(s, range) do
    if range.first == 1,
      do: shared_space!(s, if(System.get_env("DAY_LOAD") == "1", do: 50, else: 24))

    for i <- range do
      p = performer(s, "Staff #{i}")

      if s.org.mode == :master do
        rows = [
          %{
            kind: :open,
            service_ids: [s.service.id],
            performer_id: p.id,
            starts_at: moment(s, ~T[08:00:00]),
            ends_at: moment(s, ~T[20:00:00])
          }
        ]

        {:ok, plan} = Scheduling.Windows.preview(s.owner.id, s.org.id, s.branch.id, rows)

        {:ok, [_]} =
          Scheduling.Windows.apply(s.owner.id, s.org.id, s.branch.id, rows, plan, "manual-#{i}")
      else
        shift(s, p, %{day: s.day, weekday: nil})
      end

      {:ok, [id]} =
        Bookings.book(s.owner.id, s.org.id, "visit-#{i}", s.customer.id, [
          selection(s, moment(s, ~T[10:00:00]), p)
        ])

      %{person: p, id: id}
    end
    |> hd()
  end
end
