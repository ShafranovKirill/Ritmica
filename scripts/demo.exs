alias Ritmica.Repo

unless Mix.env() == :dev and Repo.config()[:database] == "ritmica_demo" and
         Repo.config()[:hostname] == "127.0.0.1",
       do: raise("Use scripts/demo.sh")

defmodule RitmicaDemo.Mail do
  def deliver(%{address: address, id: id, text: text}) do
    if Regex.match?(~r/\A[a-z0-9._-]+@example\.test\z/, address) do
      File.write!(Path.join("tmp/demo-mail", address <> ".txt"), text)
    end

    {:accepted, "demo-#{id}"}
  end

  def deliver(%{id: id}), do: {:accepted, "demo-discarded-#{id}"}
end

defmodule RitmicaDemo.SMS do
  def send(:default, "+12025550142", text) do
    File.write!("tmp/demo-mail/owner-sms.txt", text)
    {:ok, "demo-sms"}
  end
end

defmodule RitmicaDemo.Address do
  def verify(%{kind: kind}) when kind in [:subdomain, :custom],
    do: {:ok, %{ownership: :verified, dns: :verified, https: :verified}}
end

defmodule RitmicaDemo.Fixtures do
  @password "Ritmica-Demo-2026!"
  alias Ritmica.{
    BenefitTypes,
    Bookings,
    Catalog,
    Counterparties,
    Customers,
    Identity,
    Organizations,
    Payments,
    Publication,
    Repo,
    Scheduling,
    SiteAddresses,
    Workplace
  }

  alias Ritmica.Organizations.OwnerSetup
  alias Ritmica.Scheduling.{Calendar, Windows}
  alias Ritmica.Workplace.Credential

  @studios [
    {"ritmica-demo", "Ритмика · Движение", "pro", "Елена Волкова", "studio.owner", "legal_entity",
     "Пилатес на реформере", "reformer"},
    {"sorella-space", "Sorella Space", "pro", "Вера Орлова", "sorella.owner", "sole_trader",
     "Йога и баланс", "hatha-yoga"},
    {"anna-master", "Анна Соколова", "master", "Анна Соколова", "master", "self_employed",
     "Мобилити", "stretching"},
    {"pavel-master", "Павел Миронов", "master", "Павел Миронов", "pavel.master", "individual",
     "Силовая подготовка", "strength"}
  ]

  def prepare do
    Repo.transact(
      fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(98323015)")

        unless Repo.exists?(Identity.Account) do
          {:ok, operator} = Identity.provision_operator("Администратор Ritmica")

          {:ok, _} =
            Workplace.provision_staff_password(operator.id, nil, "owner@example.test", @password)

          studios =
            for {spec, index} <- Enum.with_index(@studios, 1),
                do: studio(operator.id, spec, index)

          [{_, owner}, {second, _} | _] = studios
          {:ok, _} = Counterparties.assign_owner(operator.id, second, owner)
          cred = Repo.get!(Credential, owner)
          Repo.update!(Ecto.Changeset.change(cred, verified_recovery_phone: "+12025550142"))
        end

        {:ok, :ready}
      end,
      timeout: 180_000
    )
  end

  defp studio(operator, {key, name, mode, person, login, status, service_name, image}, index) do
    email = login <> "@example.test"
    attrs = %{"mode" => mode, "name" => name, "owner_name" => person, "email" => email}
    {:ok, id} = OwnerSetup.provision(operator, key, attrs, @password)
    profile = Repo.get!(OwnerSetup, id)
    owner = profile.setup_owner_id
    [first, last] = String.split(person)

    {:ok, _} =
      Counterparties.update(operator, owner, %{
        "name" => person,
        "owner_kind" => status,
        "director_first_name" => first,
        "director_last_name" => last,
        "country" => "Россия",
        "phone" => "+7999555100#{index}",
        "tax_id" => if(status == "legal_entity", do: "7700000001", else: "77000000000#{index}"),
        "legal_name" => if(status == "legal_entity", do: "ООО «Ритмика Движение»")
      })

    {:ok, _} =
      OwnerSetup.finish(owner, id, profile.setup_revision, %{
        "name" => name,
        "email" => key <> "@example.test",
        "phone" => "+7495555200#{index}",
        "time_zone" => "Europe/Moscow",
        "logo_data" => photo_bytes("classes/#{image}")
      })

    {:ok, _} =
      Organizations.set_blocks(operator, id, Ritmica.Organizations.Organization.block_keys())

    {:ok, _} = Organizations.set_catalog_public(operator, id, true)

    {:ok, cat} =
      Catalog.create_category(owner, id, %{name: "Персональные занятия", format: "individual"})

    services =
      for {title, minutes} <- [{service_name, 60}, {"Персональная консультация", 30}] do
        {:ok, service} =
          Catalog.create_service(owner, id, %{
            name: title,
            category_id: cat.id,
            duration_minutes: minutes,
            photo_data: photo("classes/#{image}")
          })

        service
      end

    group =
      if mode == "pro" do
        {:ok, cat} =
          Catalog.create_category(owner, id, %{name: "Групповые занятия", format: "group"})

        {:ok, group} =
          Catalog.create_service(owner, id, %{
            name: service_name <> " в группе",
            category_id: cat.id,
            service_type: "group",
            capacity: 6,
            duration_minutes: 60
          })

        group
      end

    if mode == "pro" do
      for {place, address} <- [{"Центр", "Лесная улица, 12"}, {"Парк", "Парковая улица, 7"}] do
        {:ok, _} =
          Organizations.create_branch(owner, id, %{
            name: name <> " · " <> place,
            address: address,
            time_zone: "Europe/Moscow",
            phone: "+7495555300#{index}"
          })
      end
    end

    {:ok, branches} = Organizations.list_branches(owner, id)

    for {branch, number} <- Enum.with_index(branches, 1) do
      trainer =
        if mode == "master" do
          {:ok, [p]} = Catalog.list_performers(owner, id)

          {:ok, p} =
            Catalog.update_performer(owner, id, p.id, %{
              position: "Мастер",
              photo_data: photo("team/0#{index}")
            })

          p
        else
          trainer_name =
            Enum.at(
              ["Анна Киреева", "Игорь Белов", "Алёна Светлова", "Максим Смирнов"],
              (index - 1) * 2 + number - 1
            )

          {:ok, p} =
            Catalog.create_performer(owner, id, %{
              name: trainer_name,
              position: "Инструктор",
              photo_data: photo("team/0#{index + number}")
            })

          {:ok, _} = Catalog.assign_performer(owner, id, branch.id, p.id)

          staff_login =
            if index == 1 && number == 1, do: "trainer", else: "#{login}.trainer#{number}"

          {:ok, _} =
            Identity.create_staff(
              owner,
              id,
              staff_login <> "@example.test",
              trainer_name,
              :performer,
              [branch.id],
              @password,
              performer_id: p.id
            )

          p
        end

      for service <- Enum.reject(services ++ [group], &is_nil/1) do
        {:ok, _} =
          Catalog.put_offering(owner, id, branch.id, trainer.id, service.id, %{
            price_minor: if(service == group, do: 120_000, else: 190_000),
            public: true
          })
      end

      fill_calendar(owner, id, branch, trainer, services, group, index, number)
    end

    if mode == "pro" do
      admin = if index == 1, do: "admin", else: "sorella.admin"

      {:ok, _} =
        Identity.create_staff(
          owner,
          id,
          admin <> "@example.test",
          "Марина Лукина",
          :admin,
          Enum.map(branches, & &1.id),
          @password,
          []
        )
    end

    form =
      if mode == "pro" do
        %{
          "form_type" => "custom",
          "conditional" =>
            Map.put(Ritmica.Publication.ConditionalPaths.defaults(), "kind", "mixed"),
          "individual" => Ritmica.Publication.IndividualScenario.defaults()
        }
      else
        %{"form_type" => "classic", "paths" => ["service_first"]}
      end

    {:ok, _} = Publication.save_draft(owner, id, form)
    {:ok, address} = SiteAddresses.claim(operator, id, :custom, key <> ".example.test")
    {:ok, _} = SiteAddresses.verify(operator, id, address.id)
    {:ok, _} = SiteAddresses.set_primary(operator, id, address.id)
    {:ok, page} = Publication.preview(owner, id)
    {:ok, _} = Publication.mark_ready(owner, id, page.revision)
    {:ok, _} = Publication.publish(operator, id, page.revision, "demo-publication")
    {id, owner}
  end

  defp fill_calendar(owner, org, b, p, services, group, index, number) do
    today = Calendar.local_date(DateTime.utc_now(), b)
    days = Enum.map(1..14, &Date.add(today, &1))

    if group do
      for weekday <- 1..7 do
        {:ok, _} =
          Scheduling.save_rule(owner, org, b.id, p.id, %{
            weekday: weekday,
            kind: :shift,
            starts_at: ~T[09:00:00],
            ends_at: ~T[18:00:00]
          })
      end

      {:ok, _} =
        Scheduling.create_series(owner, org, b.id, group.id, %{
          name: group.name,
          sessions:
            Enum.map(days, fn day ->
              %{starts_at: at(b, day, ~T[16:00:00]), performer_id: p.id, capacity: 6}
            end)
        })
    else
      rows =
        for day <- days,
            do: %{
              kind: :open,
              performer_id: p.id,
              service_ids: Enum.map(services, & &1.id),
              starts_at: at(b, day, ~T[09:00:00]),
              ends_at: at(b, day, ~T[18:00:00])
            }

      {:ok, preview} = Windows.preview(owner, org, b.id, rows)
      {:ok, _} = Windows.apply(owner, org, b.id, rows, preview, "demo-windows")
    end

    customers =
      for {name, i} <-
            Enum.with_index(["Анна Лукина", "Михаил Громов", "Валерия Котова", "Павел Юдин"], 1) do
        {:ok, c} =
          Customers.create(owner, org, b.id, %{
            name: name,
            phone: "+7999555#{index}#{number}#{i}#{i}"
          })

        service = Enum.at(services, rem(i, 2))
        key = "demo-visit-#{b.id}-#{i}"

        {:ok, [visit]} =
          Bookings.book(owner, org, key, c.id, [
            %{
              branch_id: b.id,
              performer_id: p.id,
              service_id: service.id,
              starts_at: at(b, Enum.at(days, i - 1), ~T[11:00:00])
            }
          ])

        if i <= 2, do: {:ok, _} = Payments.charge(owner, org, key <> "-cash", [visit], :cash)
        c
      end

    {:ok, [pass]} =
      BenefitTypes.create(
        owner,
        org,
        "demo-pass-#{b.id}",
        %{name: "4 занятия · " <> b.name, kind: :pass, currency: "RUB", price_minor: 680_000},
        %{visits: 4, service_id: hd(services).id}
      )

    {:ok, _} =
      BenefitTypes.issue(
        owner,
        org,
        b.id,
        "demo-issued-pass-#{b.id}",
        pass,
        hd(customers).id,
        nil
      )

    {:ok, [gift]} =
      BenefitTypes.create(
        owner,
        org,
        "demo-gift-#{b.id}",
        %{
          name: "Сертификат · " <> b.name,
          kind: :certificate,
          currency: "RUB",
          nominal_minor: 300_000
        },
        %{expires_on: nil, partial: true, combine: false}
      )

    {:ok, _} =
      BenefitTypes.issue(
        owner,
        org,
        b.id,
        "demo-issued-gift-#{b.id}",
        gift,
        List.last(customers).id,
        nil
      )
  end

  defp at(branch, day, time), do: Calendar.local_times(day, time, branch) |> List.first()

  defp photo_bytes(path),
    do: File.read!(Path.join([__DIR__, "demo_assets/sorella", path <> ".webp"]))

  defp photo(path), do: "data:image/webp;base64," <> Base.encode64(photo_bytes(path))
end

Application.put_env(:ritmica, :workplace_sms_adapter, RitmicaDemo.SMS)
Application.put_env(:ritmica, :mail_adapter, RitmicaDemo.Mail)
Application.put_env(:ritmica, :site_address_verifier, RitmicaDemo.Address)
Application.put_env(:ritmica, :demo_home, true)
{:ok, _} = Application.ensure_all_started(:ritmica)
{:ok, :ready} = RitmicaDemo.Fixtures.prepare()
IO.puts("Демо готово: http://127.0.0.1:4000/operator")
