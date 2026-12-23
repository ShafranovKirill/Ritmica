defmodule Ritmica.SchedulingFixtures do
  import Ritmica.TestFixtures

  alias Ritmica.{Catalog, Customers, Organizations, Scheduling}
  alias Ritmica.Scheduling.Calendar

  def studio(slug \\ "scheduling-studio", mode \\ :pro) do
    operator = operator()
    %{org: org, owner: owner, branch: branch} = business(operator, slug, account("Owner"), mode)
    with_catalog(%{operator: operator, org: org, owner: owner, branch: branch})
  end

  def provisioned_studio(slug, mode \\ :pro),
    do: slug |> provisioned_business(account("Owner"), mode) |> with_catalog()

  defp with_catalog(%{org: org, owner: owner, branch: branch} = studio) do
    {:ok, category} = Catalog.create_category(owner.id, org.id, %{name: "Movement"})

    {:ok, service} =
      Catalog.create_service(owner.id, org.id, %{
        name: "Pilates",
        category_id: category.id,
        duration_minutes: 30,
        buffer_before_minutes: 15,
        buffer_after_minutes: 15
      })

    {:ok, customer} =
      Customers.create(owner.id, org.id, branch.id, %{name: "Client", phone: "+79991234567"})

    day = Date.add(Calendar.local_date(DateTime.utc_now(), branch), 7)

    Map.merge(studio, %{service: service, customer: customer, day: day})
  end

  def performer(studio, name \\ "Trainer", branch \\ nil) do
    {:ok, performer} = Catalog.create_performer(studio.owner.id, studio.org.id, %{name: name})
    offer(studio, performer, branch || studio.branch)
    performer
  end

  def offer(studio, performer, branch, attrs \\ %{price_minor: 150_000, public: true}) do
    {:ok, _} = Catalog.assign_performer(studio.owner.id, studio.org.id, branch.id, performer.id)

    {:ok, offer} =
      Catalog.put_offering(
        studio.owner.id,
        studio.org.id,
        branch.id,
        performer.id,
        studio.service.id,
        attrs
      )

    offer
  end

  def shared_space!(s, capacity) do
    {:ok, [room]} = Ritmica.Spaces.list_spaces(s.owner.id, s.org.id, s.branch.id)

    {:ok, _} =
      Organizations.update_branch(s.owner.id, s.org.id, s.branch.id, %{
        spaces: [%{id: room.id, mode: :shared, capacity: capacity}]
      })

    room.id
  end

  def public!(studio) do
    {:ok, _} = Organizations.set_blocks(studio.operator.id, studio.org.id, [:online_booking])
    {:ok, _} = Organizations.set_catalog_public(studio.operator.id, studio.org.id, true)
  end

  def location_checkout(s, trainer) do
    alias Ritmica.{Publication, PublicBooking, SiteAddresses}
    org = s.org.id
    actor = s.owner.id
    branch = s.branch.id
    {:ok, address} = SiteAddresses.claim(s.operator.id, org, :subdomain, s.org.slug)
    {:ok, _} = SiteAddresses.verify(s.operator.id, org, address.id)
    {:ok, _} = SiteAddresses.set_primary(s.operator.id, org, address.id)
    {:ok, initial} = Publication.location_page(actor, org, branch)

    {:ok, page} =
      Publication.save_location_page(actor, org, branch, initial.stamp, initial.values)

    form = {s.org.slug, {:branch, :primary, branch}, nil}

    request = %{
      "branch_id" => branch,
      "performer_id" => trainer.id,
      "service_id" => s.service.id,
      "starts_at" => DateTime.to_iso8601(moment(s, ~T[10:00:00]))
    }

    {:ok, %{options: [quote]}} =
      PublicBooking.availability(
        form,
        Map.merge(
          request,
          %{"view" => "time", "date" => to_string(s.day), "week_start" => to_string(s.day)}
        )
      )

    attrs = %{
      "name" => "Гость",
      "phone" => "+79991234569",
      "requests" => [Map.put(request, "offer_token", quote.offer_token)]
    }

    {page, form, attrs}
  end

  def rule(studio, performer, attrs, branch \\ nil) do
    {:ok, rule} =
      Scheduling.save_rule(
        studio.owner.id,
        studio.org.id,
        (branch || studio.branch).id,
        performer.id,
        attrs
      )

    rule
  end

  def shift(studio, performer, attrs \\ %{}, branch \\ nil) do
    defaults = %{
      weekday: Date.day_of_week(studio.day),
      kind: :shift,
      starts_at: ~T[08:00:00],
      ends_at: ~T[20:00:00]
    }

    rule(studio, performer, Map.merge(defaults, attrs), branch)
  end

  def moment(studio, time, day \\ nil) do
    [dt] = Calendar.local_times(day || studio.day, time, studio.branch)
    dt
  end

  def selection(studio, starts_at, performer \\ :any) do
    %{
      branch_id: studio.branch.id,
      service_id: studio.service.id,
      starts_at: starts_at,
      performer_id: if(performer == :any, do: performer, else: performer.id)
    }
  end

  def series(studio, performer, starts, capacity \\ 2) do
    specs = Enum.map(starts, &%{starts_at: &1, performer_id: performer.id, capacity: capacity})

    {:ok, result} =
      Scheduling.create_series(
        studio.owner.id,
        studio.org.id,
        studio.branch.id,
        studio.service.id,
        %{name: "Reformer", sessions: specs}
      )

    result
  end
end
