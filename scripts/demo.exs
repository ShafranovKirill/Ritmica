alias Ritmica.{
  Bookings,
  Catalog,
  Customers,
  Identity,
  Organizations,
  Publication,
  Repo,
  Scheduling,
  SiteAddresses,
  Workplace
}

alias Ritmica.Organizations.Organization
alias Ritmica.Scheduling.Calendar

unless Mix.env() == :dev and Repo.config()[:database] == "ritmica_demo" and
         Repo.config()[:hostname] == "127.0.0.1",
       do: raise("Use scripts/demo.sh")

Code.require_file("demo_showcase.exs", __DIR__)

defmodule RitmicaDemo.Mail do
  def deliver(%{address: address, id: id, text: text})
      when address in [
             "studio.owner@example.test",
             "owner@example.test",
             "admin@example.test",
             "trainer@example.test",
             "master@example.test"
           ] do
    File.write!(Path.join("tmp/demo-mail", address <> ".txt"), text)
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
  def verify(%{kind: :subdomain}),
    do: {:ok, %{ownership: :verified, dns: :verified, https: :verified}}
end

defmodule RitmicaDemo.Fixtures do
  alias Ritmica.{
    BenefitTypes,
    Bookings,
    Catalog,
    Customers,
    Identity,
    Organizations,
    Payments,
    Repo,
    Scheduling,
    Workplace
  }

  alias Ritmica.Scheduling.Calendar
  alias Ritmica.Workplace.Credential

  # Public test value for the loopback-only demo defined by demo.sh.
  @password "Ritmica-Demo-2026!"

  # These showcase fixtures exercise existing studios before their data is migrated.
  def legacy_studio!(actor, name, slug, branch_name) do
    alias Ritmica.Organizations.{Branch, Organization}

    branch = %{name: branch_name, time_zone: "Europe/Moscow"}

    fingerprint =
      Organizations.fingerprint({name, slug, branch.name, branch.time_zone, nil})

    org =
      %Organization{created_by_id: actor, creation_key: slug, creation_fingerprint: fingerprint}
      |> Organization.changeset(%{name: name, slug: slug})
      |> Repo.insert!()

    %Branch{organization_id: org.id, default: true}
    |> Branch.changeset(branch)
    |> Repo.insert!()

    org
  end

  # Upgrade the two original fixture logins without moving memberships between accounts.
  # The outer seed transaction and advisory lock cover both updates.
  def migrate_logins(org) do
    with %Credential{} = old_admin <- Repo.get_by(Credential, address: "operator@example.test"),
         true <- Repo.get!(Identity.Account, old_admin.account_id).operator,
         %Credential{} = old_owner <- Repo.get_by(Credential, address: "owner@example.test"),
         false <- Repo.get!(Identity.Account, old_owner.account_id).operator,
         %Identity.Membership{revoked_at: nil} <-
           Repo.get_by(Identity.Membership,
             organization_id: org.id,
             account_id: old_owner.account_id,
             role: :owner
           ) do
      old_owner |> Ecto.Changeset.change(address: "studio.owner@example.test") |> Repo.update!()
      old_admin |> Ecto.Changeset.change(address: "owner@example.test") |> Repo.update!()
    end
  end

  def prepare(org) do
    owner = Repo.get_by!(Credential, address: "studio.owner@example.test")
    actor = owner.account_id

    platform = Repo.get_by!(Credential, address: "owner@example.test")
    account = Repo.get!(Identity.Account, platform.account_id)

    if account.operator && account.name == "Демо-оператор" do
      account |> Identity.Account.changeset(%{name: "Администратор Ritmica"}) |> Repo.update!()
    end

    if admin = Repo.get_by(Credential, address: "admin@example.test") do
      account = Repo.get!(Identity.Account, admin.account_id)

      if account.name in ["Администратор Петроградской", "Администратор"] do
        account |> Identity.Account.changeset(%{name: "Управляющий"}) |> Repo.update!()
      end
    end

    # A fixture login can be renamed in the staff editor.
    unless Repo.get_by(Ritmica.Scheduling.Command,
             organization_id: org.id,
             operation: "book",
             key: "demo-branch-visit-1-0"
           ) do
      {:ok, [original | _]} = Organizations.list_branches(actor, org.id)

      {:ok, branch} =
        Organizations.create_branch(actor, org.id, %{
          name: "Студия на Петроградской",
          time_zone: "Europe/Moscow"
        })

      {:ok, movement} = Catalog.create_category(actor, org.id, %{name: "Групповые программы"})
      {:ok, recovery} = Catalog.create_category(actor, org.id, %{name: "Массаж и восстановление"})

      {:ok, pilates} = service(actor, org, movement, "Пилатес на реформере", 55)
      {:ok, yoga} = service(actor, org, movement, "Йога для начинающих", 60)
      {:ok, functional} = service(actor, org, movement, "Функциональная тренировка", 50)
      {:ok, massage} = service(actor, org, recovery, "Спортивный массаж", 45)
      {:ok, relaxation} = service(actor, org, recovery, "Мягкое восстановление", 40)

      {:ok, [pass]} =
        BenefitTypes.create(
          actor,
          org.id,
          "demo-pilates-pass",
          %{
            name: "8 занятий на реформере",
            kind: :pass,
            currency: "RUB",
            price_minor: 1_320_000
          },
          %{visits: 8, service_id: pilates.id}
        )

      {:ok, [certificate]} =
        BenefitTypes.create(
          actor,
          org.id,
          "demo-spa-certificate",
          %{
            name: "Подарочный сертификат на 5 000 ₽",
            kind: :certificate,
            currency: "RUB",
            nominal_minor: 500_000
          },
          %{expires_on: nil, partial: true, combine: false}
        )

      {:ok, reformer} = performer(actor, org, "Елена Волкова", "Тренер по пилатесу")
      {:ok, yogi} = performer(actor, org, "Ольга Лебедева", "Инструктор по йоге")
      {:ok, coach} = performer(actor, org, "Артём Смирнов", "Фитнес-тренер")
      {:ok, therapist} = performer(actor, org, "Максим Егоров", "Массажист")

      {:ok, _} = offer(actor, org, original, reformer, pilates, 190_000)
      {:ok, _} = offer(actor, org, branch, reformer, pilates, 165_000)
      {:ok, _} = offer(actor, org, branch, yogi, yoga, 130_000)
      {:ok, _} = offer(actor, org, branch, coach, functional, 145_000)
      {:ok, _} = offer(actor, org, branch, therapist, massage, 230_000)
      {:ok, _} = offer(actor, org, branch, therapist, relaxation, 195_000)

      for {person, location} <- [
            {reformer, original},
            {reformer, branch},
            {yogi, branch},
            {coach, branch},
            {therapist, branch}
          ] do
        save_shifts(actor, org, location, person)
      end

      first_day = Calendar.local_date(DateTime.utc_now(), branch) |> Date.add(1)

      for {location, person, item, hour, label, capacity} <- [
            {original, reformer, pilates, ~T[10:00:00], "Реформер (утренняя группа)", 4},
            {branch, reformer, pilates, ~T[17:00:00], "Реформер (вечерняя группа)", 6},
            {branch, yogi, yoga, ~T[12:00:00], "Йога для начинающих", 8},
            {branch, coach, functional, ~T[15:00:00], "Групповая функциональная тренировка", 6}
          ] do
        # Three populated days, followed by weekly meetings for the next twelve weeks.
        days =
          Enum.map(0..2, &Date.add(first_day, &1)) ++
            Enum.map(1..12, &Date.add(first_day, &1 * 7))

        sessions =
          for day <- days do
            %{
              starts_at: local_time(location, day, hour),
              performer_id: person.id,
              capacity: capacity
            }
          end

        {:ok, _} =
          Scheduling.create_series(actor, org.id, location.id, item.id, %{
            name: label,
            sessions: sessions
          })
      end

      for {index, person, item, hour, name} <- [
            {1, reformer, pilates, ~T[11:00:00], "Екатерина Морозова"},
            {2, yogi, yoga, ~T[14:00:00], "Вера Никитина"},
            {3, coach, functional, ~T[16:30:00], "Николай Павлов"},
            {4, therapist, massage, ~T[13:00:00], "Алёна Фёдорова"},
            {5, therapist, relaxation, ~T[16:00:00], "Игорь Соловьёв"}
          ] do
        {:ok, customer} =
          Customers.create(actor, org.id, branch.id, %{
            name: name,
            phone: "+7900555000#{index}"
          })

        for offset <- 0..2 do
          key = "demo-branch-visit-#{index}-#{offset}"
          day = Date.add(first_day, offset)

          {:ok, [visit]} =
            Bookings.book(actor, org.id, key, customer.id, [
              %{
                branch_id: branch.id,
                performer_id: person.id,
                service_id: item.id,
                starts_at: local_time(branch, day, hour)
              }
            ])

          if index == 4 and offset == 0 do
            {:ok, _} = Payments.charge(actor, org.id, "#{key}-cash", [visit], :cash)
          end
        end

        case index do
          1 ->
            {:ok, _} =
              BenefitTypes.issue(
                actor,
                org.id,
                branch.id,
                "demo-branch-pass",
                pass,
                customer.id,
                nil
              )

          4 ->
            {:ok, _} =
              BenefitTypes.issue(
                actor,
                org.id,
                branch.id,
                "demo-branch-certificate",
                certificate,
                customer.id,
                nil
              )

          _ ->
            :ok
        end
      end

      {:ok, _} =
        Identity.create_staff(
          actor,
          org.id,
          "admin@example.test",
          "Управляющий",
          :admin,
          [branch.id],
          @password,
          []
        )

      {:ok, _} =
        Identity.create_staff(
          actor,
          org.id,
          "trainer@example.test",
          reformer.name,
          :performer,
          [original.id, branch.id],
          @password,
          performer_id: reformer.id
        )

      {:ok, _} =
        Identity.create_staff(
          actor,
          org.id,
          "master@example.test",
          therapist.name,
          :performer,
          [branch.id],
          @password,
          performer_id: therapist.id
        )
    end

    for address <- ~w(studio.owner@example.test owner@example.test) do
      credential = Repo.get_by!(Credential, address: address)
      password_hash = demo_hash(credential.password_hash)

      if password_hash != credential.password_hash or credential.offer_password_change or
           credential.password_failures > 0 do
        credential
        |> Ecto.Changeset.change(
          password_hash: password_hash,
          offer_password_change: false,
          password_failures: 0,
          last_failure: nil
        )
        |> Repo.update!()
      end
    end
  end

  defp service(actor, org, category, name, minutes),
    do:
      Catalog.create_service(actor, org.id, %{
        category_id: category.id,
        name: name,
        duration_minutes: minutes
      })

  defp performer(actor, org, name, position),
    do: Catalog.create_performer(actor, org.id, %{name: name, position: position})

  defp offer(actor, org, branch, person, service, price) do
    with {:ok, _} <- Catalog.assign_performer(actor, org.id, branch.id, person.id) do
      Catalog.put_offering(actor, org.id, branch.id, person.id, service.id, %{
        price_minor: price,
        public: true
      })
    end
  end

  defp save_shifts(actor, org, branch, person) do
    for weekday <- 1..7 do
      {:ok, _} =
        Scheduling.save_rule(actor, org.id, branch.id, person.id, %{
          weekday: weekday,
          kind: :shift,
          starts_at: ~T[09:00:00],
          ends_at: ~T[20:00:00]
        })
    end
  end

  defp local_time(branch, day, time) do
    [starts_at] = Calendar.local_times(day, time, branch)
    starts_at
  end

  defp demo_hash(<<salt::binary-size(16), _hash::binary-size(32)>>), do: derive(salt)
  defp demo_hash(_), do: derive(:crypto.strong_rand_bytes(16))

  # Match the Workplace credential format for these development fixture accounts only.
  defp derive(salt), do: salt <> :crypto.pbkdf2_hmac(:sha256, @password, salt, 600_000, 32)
end

Code.require_file("demo_sorella.exs", __DIR__)

Application.put_env(:ritmica, :workplace_sms_adapter, RitmicaDemo.SMS)
Application.put_env(:ritmica, :mail_adapter, RitmicaDemo.Mail)
Application.put_env(:ritmica, :site_address_verifier, RitmicaDemo.Address)
Application.put_env(:ritmica, :demo_home, true)
{:ok, _} = Application.ensure_all_started(:ritmica)

slug = "ritmica-demo"

{:ok, _} =
  Repo.transact(fn ->
    Repo.query!("SELECT pg_advisory_xact_lock(98323015)")

    unless Repo.get_by(Organization, slug: slug) do
      {:ok, operator} = Identity.provision_operator("Администратор Ritmica")
      {:ok, owner} = Identity.create_account(%{name: "Владелец студии"})
      {:ok, _} = Workplace.provision_address(owner.id, "studio.owner@example.test")
      {:ok, _} = Workplace.provision_address(operator.id, "owner@example.test")

      org =
        RitmicaDemo.Fixtures.legacy_studio!(
          operator.id,
          "Ритмика (демо)",
          slug,
          "Студия на Арбате"
        )

      {:ok, invite} = Identity.invite(operator.id, org.id, owner.id, :owner, [])
      {:ok, _} = Identity.accept_invitation(owner.id, invite.token)
      {:ok, [branch]} = Organizations.list_branches(owner.id, org.id)
      {:ok, _} = Organizations.set_blocks(operator.id, org.id, Organization.block_keys())
      {:ok, _} = Organizations.set_catalog_public(operator.id, org.id, true)
      {:ok, category} = Catalog.create_category(owner.id, org.id, %{name: "Движение"})
      today = Calendar.local_date(DateTime.utc_now(), branch)

      for {service_name, trainer_name, price, hour} <- [
            {"Пилатес", "Анна Соколова", 180_000, 11},
            {"Стретчинг", "Ирина Орлова", 150_000, 15}
          ] do
        {:ok, service} =
          Catalog.create_service(owner.id, org.id, %{
            name: service_name,
            category_id: category.id,
            duration_minutes: 60
          })

        {:ok, trainer} =
          Catalog.create_performer(owner.id, org.id, %{
            name: trainer_name,
            position: "Тренер (#{service_name})",
            specialization: service_name
          })

        {:ok, _} = Catalog.assign_performer(owner.id, org.id, branch.id, trainer.id)

        {:ok, _} =
          Catalog.put_offering(owner.id, org.id, branch.id, trainer.id, service.id, %{
            price_minor: price,
            public: true
          })

        for weekday <- 1..7 do
          {:ok, _} =
            Scheduling.save_rule(owner.id, org.id, branch.id, trainer.id, %{
              weekday: weekday,
              kind: :shift,
              starts_at: ~T[09:00:00],
              ends_at: ~T[20:00:00]
            })
        end

        for {name, day} <- [{"Мария", 1}, {"Александр", 2}, {"Дарья", 3}] do
          {:ok, customer} =
            Customers.create(owner.id, org.id, branch.id, %{
              name: "#{name} (#{service_name})",
              phone: "+7900000#{hour}0#{day}"
            })

          [start] = Calendar.local_times(Date.add(today, day), Time.new!(hour, 0, 0), branch)

          {:ok, [_]} =
            Bookings.book(owner.id, org.id, "demo-#{hour}-#{day}", customer.id, [
              %{
                branch_id: branch.id,
                performer_id: trainer.id,
                service_id: service.id,
                starts_at: start
              }
            ])
        end

        [start] = Calendar.local_times(Date.add(today, 1), ~T[18:00:00], branch)

        {:ok, _} =
          Scheduling.create_series(owner.id, org.id, branch.id, service.id, %{
            name: "#{service_name} в группе",
            sessions: [%{starts_at: start, performer_id: trainer.id, capacity: 6}]
          })
      end

      {:ok, _} =
        Publication.save_draft(owner.id, org.id, %{"vk" => false, "call" => false, "sms" => false})

      {:ok, page} = Publication.preview(owner.id, org.id)
      {:ok, address} = SiteAddresses.claim(operator.id, org.id, :subdomain, slug)
      {:ok, _} = SiteAddresses.verify(operator.id, org.id, address.id)
      {:ok, _} = SiteAddresses.set_primary(operator.id, org.id, address.id)
      {:ok, _} = Publication.mark_ready(owner.id, org.id, page.revision)
      {:ok, _} = Publication.publish(operator.id, org.id, page.revision, "demo-publication")
    end

    org = Repo.get_by!(Organization, slug: slug)
    RitmicaDemo.Fixtures.migrate_logins(org)
    RitmicaDemo.Fixtures.prepare(org)

    credential = Repo.get_by!(Workplace.Credential, address: "studio.owner@example.test")
    operator = Repo.get_by!(Workplace.Credential, address: "owner@example.test")
    RitmicaDemo.Sorella.prepare(operator.account_id, credential.account_id)

    for slug <- ["ritmica-demo", "sorella-space-demo"] do
      RitmicaDemo.Showcase.prepare(credential.account_id, Repo.get_by!(Organization, slug: slug))
    end

    if is_nil(credential.verified_recovery_phone) do
      credential
      |> Ecto.Changeset.change(verified_recovery_phone: "+12025550142")
      |> Repo.update!()
    end

    {:ok, :ready}
  end)

IO.puts("Демо готово: http://127.0.0.1:4000/ и http://127.0.0.1:4000/public/ritmica-demo/form")
