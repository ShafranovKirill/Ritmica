defmodule RitmicaDemo.Showcase do
  import Ecto.Query

  alias Ritmica.{
    BenefitTypes,
    Bookings,
    Catalog,
    Customers,
    Organizations,
    Payments,
    Publication,
    Repo,
    Scheduling
  }

  alias Ritmica.Catalog.{Performer, Service}
  alias Ritmica.Publication.Media
  alias Ritmica.Scheduling.{Calendar, Command}

  @assets Path.join(__DIR__, "demo_assets/sorella")

  def prepare(actor, org) do
    # The outer demo transaction serializes startup and rolls the marker back on failure.
    {:ok, _} =
      Command.run(
        org.id,
        "demo.showcase",
        "v1",
        :v1,
        fn ->
          {:ok, branches} = Organizations.list_branches(actor, org.id)

          {:ok, category} =
            Catalog.create_category(actor, org.id, %{name: "Персональные программы"})

          for {branch, index} <- Enum.with_index(branches) do
            branch_program(actor, org, branch, category, index)
          end

          photos(org.id, Performer, "team")
          photos(org.id, Service, "classes")
          cover(actor, org.id)
          {:ok, []}
        end,
        fn ids -> {:ok, ids} end
      )
  end

  # Allocate against the booking window as it stood the day before the demo visit.
  defp seed_booking(actor, org, customer, [request]) do
    alias Ritmica.Scheduling.{BookingAllocation, BookingScope}

    Ritmica.Access.run_locked(actor, org, :book, "FOR SHARE", fn member ->
      with {:ok, requests} <- BookingAllocation.normalize_requests([request], member),
           {:ok, context} <- BookingScope.lock_resources(member, org, requests) do
        BookingAllocation.create_all(
          member,
          customer,
          requests,
          %{context | now: DateTime.add(request.starts_at, -1, :day)},
          nil,
          []
        )
      end
    end)
  end

  defp photos(org, schema, directory) do
    files = Path.wildcard(Path.join([@assets, directory, "*.webp"]))

    ids =
      Repo.all(
        from(row in schema,
          where: row.organization_id == ^org and is_nil(row.photo_data),
          order_by: row.id,
          select: row.id
        )
      )

    for {id, i} <- Enum.with_index(ids) do
      file = Enum.at(files, rem(i, length(files)))
      image = "data:image/webp;base64," <> Base.encode64(File.read!(file))
      row = Repo.get!(schema, id)
      row |> schema.changeset(%{photo_data: image}) |> Repo.update!()
    end
  end

  defp cover(actor, org) do
    unless Repo.get_by(Publication.Page, organization_id: org, legacy: true) do
      {:ok, _} = Publication.save_draft(actor, org, %{})
    end

    {:ok, page} = Publication.preview(actor, org)
    theme = page.content["theme"] || %{}

    unless get_in(theme, ["media", "cover"]) do
      {:ok, id} =
        Media.upload(
          actor,
          org,
          page.id,
          "cover",
          File.read!(Path.join(@assets, "classes/barre.webp"))
        )

      media = Map.put(theme["media"] || %{}, "cover", Media.frames(id, "cover"))

      {:ok, _} =
        Publication.save_draft(
          actor,
          org,
          page.id,
          %{"theme" => Map.put(theme, "media", media)},
          page.revision
        )
    end
  end

  defp branch_program(actor, org, branch, category, index) do
    name = Enum.at(["Алина Зорина", "Ирина Миронова"], rem(index, 2))

    {:ok, person} =
      Catalog.create_performer(actor, org.id, %{
        name: name,
        position: "Тренер персональных программ"
      })

    {:ok, _} = Catalog.assign_performer(actor, org.id, branch.id, person.id)

    names =
      if org.slug == "ritmica-demo",
        do: ["Диагностика движения", "Силовая подготовка"],
        else: ["Баланс и осанка", "Мобильность суставов"]

    services =
      for {title, i} <- Enum.with_index(names) do
        {:ok, service} =
          Catalog.create_service(actor, org.id, %{
            name: title,
            category_id: category.id,
            duration_minutes: 45
          })

        {:ok, _} =
          Catalog.put_offering(actor, org.id, branch.id, person.id, service.id, %{
            price_minor: 180_000 + i * 60_000,
            public: true
          })

        service
      end

    for weekday <- 1..7 do
      {:ok, _} =
        Scheduling.save_rule(actor, org.id, branch.id, person.id, %{
          weekday: weekday,
          kind: :shift,
          starts_at: ~T[09:00:00],
          ends_at: ~T[19:00:00]
        })
    end

    customers =
      for {name, i} <-
            Enum.with_index(["Анна Лукина", "Михаил Громов", "Валерия Котова", "Павел Юдин"]) do
        {:ok, customer} =
          Customers.create(actor, org.id, branch.id, %{
            name: name,
            phone: "+7998" <> String.pad_leading(to_string(branch.id * 10 + i), 7, "0")
          })

        customer
      end

    today = Calendar.local_date(DateTime.utc_now(), branch)

    for offset <- -30..7 do
      seq = offset + 30
      customer = Enum.at(customers, rem(seq, 4))
      service = Enum.at(services, rem(seq, 2))

      [start] =
        Calendar.local_times(Date.add(today, offset), Time.new!(10 + rem(seq, 6), 0, 0), branch)

      key = "showcase-#{branch.id}-#{seq}"

      {:ok, [id]} =
        seed_booking(actor, org.id, customer.id, [
          %{
            branch_id: branch.id,
            performer_id: person.id,
            service_id: service.id,
            starts_at: start
          }
        ])

      if offset < 0 do
        case rem(seq, 8) do
          1 ->
            {:ok, _} = Bookings.cancel(actor, org.id, key <> "-cancel", id, "По просьбе клиента")

          2 ->
            {:ok, _} = Bookings.no_show(actor, org.id, key <> "-miss", id, "Клиент не пришёл")

          _ ->
            {:ok, _} = Payments.charge(actor, org.id, key <> "-cash", [id], :cash)
            {:ok, _} = Bookings.complete(actor, org.id, key <> "-done", id, "Занятие проведено")
        end
      end
    end

    sessions =
      for offset <- [1, 3, 5, 7] do
        [start] = Calendar.local_times(Date.add(today, offset), ~T[17:00:00], branch)
        %{starts_at: start, performer_id: person.id, capacity: 6}
      end

    {:ok, _} =
      Scheduling.create_series(actor, org.id, branch.id, hd(services).id, %{
        name: "Практика в мини-группе",
        sessions: sessions
      })

    for {kind, title, attrs, terms} <- [
          {:pass, "Персональная программа на 4 визита", %{price_minor: 640_000},
           %{visits: 4, service_id: hd(services).id}},
          {:certificate, "Сертификат на занятия", %{nominal_minor: 300_000},
           %{expires_on: nil, partial: true, combine: false}}
        ] do
      key = "showcase-#{branch.id}-#{kind}"

      {:ok, [type]} =
        BenefitTypes.create(
          actor,
          org.id,
          key,
          Map.merge(attrs, %{name: title, kind: kind, currency: "RUB"}),
          terms
        )

      {:ok, _} =
        BenefitTypes.issue(actor, org.id, branch.id, key <> "-issue", type, hd(customers).id, nil)
    end
  end
end
