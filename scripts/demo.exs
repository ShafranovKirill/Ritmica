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

defmodule RitmicaDemo.Mail do
  def deliver(%{address: address, id: id, text: text})
      when address in ["owner@example.test", "operator@example.test"] do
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
      {:ok, operator} = Identity.provision_operator("Демо-оператор")
      {:ok, owner} = Identity.create_account(%{name: "Владелец студии"})
      {:ok, _} = Workplace.provision_address(owner.id, "owner@example.test")
      {:ok, _} = Workplace.provision_address(operator.id, "operator@example.test")

      {:ok, org} =
        Organizations.create(operator.id, slug, %{name: "Ритмика · Демо", slug: slug}, %{
          name: "Студия на Арбате",
          time_zone: "Europe/Moscow"
        })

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
            position: "Тренер · #{service_name}",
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
              name: "#{name} · #{service_name}",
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

    credential = Repo.get_by!(Workplace.Credential, address: "owner@example.test")

    if is_nil(credential.verified_recovery_phone) do
      credential
      |> Ecto.Changeset.change(verified_recovery_phone: "+12025550142")
      |> Repo.update!()
    end

    {:ok, :ready}
  end)

IO.puts("Демо готово: http://127.0.0.1:4000/ и http://127.0.0.1:4000/public/ritmica-demo/form")
