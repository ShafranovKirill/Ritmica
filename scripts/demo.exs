alias Ritmica.Repo

demo_host = if System.get_env("RITMICA_DEMO_CONTAINER") == "1", do: "postgres", else: "127.0.0.1"

unless Mix.env() == :dev and Repo.config()[:database] == "ritmica_demo" and
         Repo.config()[:hostname] == demo_host,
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
  import Ecto.Query
  @password "Ritmica-Demo-2026!"
  alias Ritmica.{
    BenefitTypes,
    Bookings,
    Catalog,
    Command,
    Counterparties,
    Customers,
    Identity,
    OrganizationStorage,
    Organizations,
    Payments,
    Publication,
    Repo,
    Scheduling,
    SiteAddresses,
    Spaces,
    Workplace
  }

  alias Ritmica.Organizations.{Organization, OwnerSetup}

  alias Ritmica.Scheduling.{
    Booking,
    BookingEditor,
    Calendar,
    Groups,
    Series,
    Session,
    Window,
    Windows
  }

  alias Ritmica.Spaces.Availability
  alias Ritmica.Workplace.Credential

  @sorella_group_price 130_000
  @centre_address "Лесная улица, 8/12"
  @centre_map_url "https://yandex.ru/maps/?text=" <>
                    URI.encode_www_form("Москва, " <> @centre_address)
  @legacy_map_url "https://yandex.ru/maps/?text=" <>
                    URI.encode_www_form("Москва, Лесная улица, 12")
  @sorella_booking_slug "online-booking"
  @sorella_booking_key "local-demo-online-booking"
  @sorella_portrait_crop %{"x" => 0, "y" => 0, "width" => 1, "height" => 0.8, "rotation" => 0}
  @sorella_old_crop Map.put(@sorella_portrait_crop, "y", 0.1)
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

  @sorella_classes [
    {"reformer", "Пилатес на реформере", "Пилатес на реформере в группе", 55, 6},
    {"mat-pilates", "Пилатес на коврике", "Пилатес на коврике в группе", 50, 8},
    {"hatha-yoga", "Йога и баланс", "Йога и баланс в группе", 60, 6},
    {"stretching", "Стретчинг", "Стретчинг в группе", 50, 8},
    {"barre", "Barre", "Barre в группе", 50, 8},
    {"strength", "Тренировка с гантелями", "Силовая тренировка в группе", 50, 6}
  ]

  @sorella_team [
    {"Центр",
     [
       {"01", "Ирина Коваль", "reformer", [1, 2, 4, 6], ~T[08:00:00],
        "Знакомит с реформером и помогает освоить базовые упражнения."},
       {"02", "Софья Левина", "mat-pilates", [2, 3, 5, 7], ~T[10:00:00],
        "Ведёт пилатес с акцентом на дыхание, осанку и контроль движения."},
       {"05", "Юлия Рыжова", "barre", [1, 3, 5, 6], ~T[12:00:00],
        "Обучает упражнениям у станка и подбирает нагрузку под уровень группы."},
       {"08", "Артём Петров", "strength", [2, 4, 5, 7], ~T[14:00:00],
        "Разбирает технику упражнений с гантелями и помогает постепенно увеличивать нагрузку."}
     ]},
    {"Парк",
     [
       {"06", "Ольга Морозова", "strength", [1, 2, 4, 6], ~T[08:00:00],
        "Ведёт силовые тренировки для начинающих и помогает подобрать рабочий вес."},
       {"07", "Елена Крылова", "reformer", [2, 3, 5, 7], ~T[10:00:00],
        "Ведёт пилатес на реформере с акцентом на точность движений и устойчивость."},
       {"09", "Никита Лебедев", "stretching", [1, 3, 5, 6], ~T[12:00:00],
        "Помогает развивать подвижность и подбирает варианты упражнений без боли."},
       {"10", "Роман Миронов", "hatha-yoga", [2, 4, 5, 7], ~T[14:00:00],
        "Ведёт хатха-йогу с дыхательными практиками и упражнениями на баланс."}
     ]}
  ]

  def prepare do
    Repo.transact(
      fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(98323015)")

        unless Repo.exists?(Identity.Account) do
          {:ok, operator} = Identity.provision_operator("Администратор платформы")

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

        expand_sorella()
        complete_demo_profiles()
        complete_demo_counterparties()
        complete_sorella_portraits()
        {:ok, complete_sorella_booking_page()}
      end,
      timeout: 180_000
    )
  end

  defp complete_sorella_portraits do
    with true <- Ritmica.Media.Storage.configured?(),
         %Organization{id: org} <-
           Repo.get_by(Organization, creation_key: "sorella-space", mode: :pro),
         %OwnerSetup{setup_owner_id: owner} <- Repo.get(OwnerSetup, org),
         {:ok, staff} <- Catalog.list_performers(owner, org, with_photos: true) do
      # Match both the seeded staff name and the exact original photo. Once manually
      # recropped or replaced, an S3 asset no longer carries its legacy digest.
      portraits =
        for {_, trainers} <- @sorella_team,
            {portrait, name, _, _, _, _} <- trainers,
            into: %{},
            do: {name, portrait}

      portraits = Map.merge(portraits, %{"Алёна Светлова" => "03", "Максим Смирнов" => "04"})

      for trainer <- staff,
          portrait = portraits[trainer.name],
          portrait != nil do
        data = photo("team/" <> portrait)
        digest = :crypto.hash(:sha256, data)

        case Ritmica.Media.status(owner, org, trainer.id) do
          {:ok, %{active: nil, pending: nil}} when trainer.photo_data == data ->
            {:ok, _} = Ritmica.Media.queue_legacy(org, trainer.id, @sorella_portrait_crop)

          {:ok, %{active: %{id: id, legacy_digest: ^digest, crop: crop}, pending: nil}}
          when crop == @sorella_old_crop ->
            {:ok, _} =
              Ritmica.Media.recrop(
                owner,
                org,
                trainer.id,
                Map.put(@sorella_portrait_crop, "asset_id", id)
              )

          _ ->
            :ok
        end
      end
    end
  end

  defp complete_sorella_booking_page do
    with %Organization{id: org, slug: slug} <-
           Repo.get_by(Organization, creation_key: "sorella-space", mode: :pro),
         %OwnerSetup{setup_owner_id: owner} <- Repo.get(OwnerSetup, org),
         %Credential{account_id: operator} <-
           Repo.get_by(Credential, address: "owner@example.test"),
         {:ok, branches} <- Organizations.list_branches(owner, org),
         %{id: branch_id} <- Enum.find(branches, &(&1.name == "Sorella Space · Центр")),
         {:ok, branch} <- Organizations.get_branch(owner, org, branch_id, :branch_settings),
         {:ok, pages} <- Publication.list_forms(owner, org) do
      links =
        missing_fields(branch, %{
          instagram_url: "https://www.instagram.com/instagram/",
          vk_url: "https://vk.com/team",
          telegram_url: "https://t.me/telegram"
        })
        |> Map.merge(centre_map(branch))

      if links != %{} do
        {:ok, _} = Organizations.update_branch(owner, org, branch_id, links)
      end

      # Only the release created by this fixture may disambiguate old demo forms.
      {:ok, seeded} =
        OrganizationStorage.run(org, fn ->
          {:ok,
           Repo.one(
             from(v in Publication.Version,
               where: v.organization_id == ^org and v.release_key == ^@sorella_booking_key,
               select: v.form_id,
               distinct: true
             )
           )}
        end)

      case Enum.find(pages, &(&1.id == seeded)) do
        %{version_id: version, content: %{"branch_ids" => [^branch_id]}} = page
        when is_integer(version) ->
          Application.put_env(:ritmica, :demo_location_forms, %{{org, branch_id} => page.id})
          Publication.PublishedForm.permanent_path(slug, page)

        nil when is_nil(seeded) ->
          case Publication.location_page(owner, org, branch_id) do
            {:ok, %{status: :editor, new: false, form: form}} ->
              page = Enum.find(pages, &(&1.id == form))
              Publication.PublishedForm.permanent_path(slug, page)

            {:ok, %{status: :editor, new: true}} ->
              unless Enum.any?(
                       pages,
                       &(&1.converted_workspace or &1.slug == @sorella_booking_slug)
                     ) do
                page = create_sorella_booking_page(owner, operator, org, branch_id)

                if (branch.works || %{})["location"] in [nil, []] do
                  photos =
                    for image <- ~w(mat-pilates hatha-yoga stretching),
                        do: %{"data" => photo("classes/" <> image)}

                  {:ok, _} =
                    Organizations.update_branch(owner, org, branch_id, %{
                      works: %{"location" => photos}
                    })
                end

                Publication.PublishedForm.permanent_path(slug, page)
              end

            _ ->
              nil
          end

        _ ->
          nil
      end
    else
      _ -> nil
    end
  end

  # Only migrate the original demo address. Keep user-selected points and links.
  defp centre_map(%{address: address, map_point: nil, map_url: url, yandex_url: yandex})
       when address in ["Лесная улица, 12", "Москва, Лесная улица, 12", @centre_address] and
              url in [nil, "", @legacy_map_url, @centre_map_url] and
              yandex in [nil, "", @legacy_map_url, @centre_map_url] do
    %{
      address: @centre_address,
      map_url: @centre_map_url,
      yandex_url: @centre_map_url,
      map_point: %{
        "address" => @centre_address,
        "confirmed" => true,
        "source" => "dadata",
        "lat" => 55.777862,
        "lon" => 37.58819
      },
      map_preview: photo("centre-map")
    }
  end

  defp centre_map(%{
         address: @centre_address,
         map_point: %{"lat" => 55.777862, "lon" => 37.58819},
         has_map_preview: false
       }),
       do: %{map_preview: photo("centre-map")}

  defp centre_map(_), do: %{}

  defp create_sorella_booking_page(owner, operator, org, branch) do
    {:ok, page} =
      Publication.create_form(owner, org, %{
        "name" => "Онлайн-запись — Центр",
        "slug" => @sorella_booking_slug,
        "type" => "classic",
        "branch_ids" => [branch]
      })

    {:ok, cover} =
      Publication.upload_cover(owner, org, page.id, photo_bytes("classes/reformer"), nil)

    theme = %{
      "name" => "Sorella Space · Центр",
      "description" =>
        "Студия движения в Москве. Пилатес, йога, стретчинг и индивидуальные тренировки.",
      "performers" => "Тренеры",
      "services" => "Тренировки",
      "button_color" => Publication.Branding.default_color("button_color"),
      "icon_color" => Publication.Branding.default_color("icon_color"),
      "background_color" => "#f7f5f0",
      "media" => %{"cover" => Publication.Appearance.frames(cover, "cover")}
    }

    {:ok, saved} =
      Publication.save_draft(owner, org, page.id, %{"theme" => theme}, page.revision)

    {:ok, _} = Publication.mark_ready(owner, org, page.id, saved.revision, nil)
    {:ok, _} = Publication.publish(operator, org, page.id, saved.revision, @sorella_booking_key)
    {:ok, plan} = Publication.plan_legacy_transition(operator, org)
    {:ok, _} = Publication.switch_booking_page(operator, org, page.id, plan.fingerprint)
    page
  end

  defp complete_demo_counterparties do
    with %Credential{account_id: operator} <-
           Repo.get_by(Credential, address: "owner@example.test"),
         :ok <- Ritmica.Access.operator(operator) do
      for {{_, _, _, person, login, status, _, _}, index} <- Enum.with_index(@studios, 1),
          %Credential{account_id: id} <-
            [Repo.get_by(Credential, address: login <> "@example.test")],
          %Counterparties{owner_kind: ^status} = profile <-
            [Repo.get(Counterparties, id, log: false)] do
        [first, last] = String.split(person)

        defaults =
          %{
            director_first_name: first,
            director_last_name: last,
            country: "Россия",
            phone: "+7999555100#{index}",
            tax_id: if(status == "legal_entity", do: "7700000001", else: "77000000000#{index}"),
            bank_name: "Демо Банк",
            bank_bik: "000000001",
            settlement_account: String.pad_leading(Integer.to_string(index), 20, "0"),
            correspondent_account: String.duplicate("0", 19) <> "9"
          }
          |> Map.merge(demo_business_details(status, person))
          |> Map.merge(demo_fiscal_details(profile))

        attrs = missing_fields(profile, defaults)

        if attrs != %{} do
          {:ok, _} = Counterparties.update(operator, id, attrs)
        end
      end
    end
  end

  defp demo_business_details("legal_entity", _person),
    do: %{
      legal_name: "ООО «Ритмика Движение»",
      ogrn: "1000000000000",
      kpp: "770001001",
      registration_address: "Демонстрационный адрес: г. Москва, Лесная улица, 12"
    }

  defp demo_business_details("sole_trader", person),
    do: %{
      legal_name: "ИП " <> person,
      ogrnip: "300000000000000",
      registration_address: "Демонстрационный адрес: г. Москва, Парковая улица, 7"
    }

  defp demo_business_details(_, _person), do: %{}

  defp demo_fiscal_details(profile) do
    default_regime =
      case profile.owner_kind do
        "legal_entity" -> "simplified"
        kind when kind in ["sole_trader", "self_employed"] -> "professional_income"
        _ -> nil
      end

    # Fill the matching pair of demo defaults without inferring the other
    # value from a different regime or rate selected by the operator.
    if default_regime && profile.tax_regime in [nil, "", default_regime] &&
         profile.vat_mode in [nil, "", "no_vat"],
       do: %{tax_regime: default_regime, vat_mode: "no_vat"},
       else: %{}
  end

  defp complete_demo_profiles do
    for {key, _name, mode, person, _login, _status, service_name, image} <- @studios,
        %Organization{id: org} <- [Repo.get_by(Organization, creation_key: key)],
        %OwnerSetup{setup_owner_id: owner} <- [Repo.get(OwnerSetup, org)] do
      {:ok, branches} = Organizations.list_branches(owner, org)

      for branch <- branches,
          details <- [demo_location(key, branch.name)],
          details != nil do
        {:ok, profile} = Organizations.get_branch(owner, org, branch.id, :branch_settings)
        complete_location(owner, org, profile, key, details)
        complete_future_spaces(owner, org, branch, key, service_name)
        if mode == "master", do: refresh_master_windows(owner, org, branch)
        ensure_future_visit(owner, org, branch)
      end

      complete_catalog(owner, org, branches, key, service_name, image)
      complete_staff(owner, org, person, service_name, mode)
    end
  end

  defp demo_location("ritmica-demo", "Ритмика · Движение · Центр"),
    do:
      {"Москва, Лесная улица, 12", "Отдельный вход со стороны Лесной улицы.",
       [
         {"Основной зал", "01", 8,
          "Просторный зал с реформерами для персональных и групповых тренировок."}
       ]}

  defp demo_location("ritmica-demo", "Ритмика · Движение · Парк"),
    do:
      {"Москва, Парковая улица, 7", "Вход со стороны парка.",
       [{"Основной зал", "02", 8, "Светлый зал для пилатеса и занятий с малым оборудованием."}]}

  defp demo_location("sorella-space", "Sorella Space · Центр"),
    do:
      {"Москва, Лесная улица, 12", "Вход с улицы, ориентир — стойка администратора.",
       [
         {"Большой зал", "03", 15, "Зал для групповых занятий йогой, растяжкой и пилатесом."},
         {"Зона пилатеса", "04", 6, "Общая зона с реформерами, ковриками и малым оборудованием."},
         {"Кабинет 1", "05", 1, "Отдельный кабинет для индивидуальных тренировок и консультаций."}
       ]}

  defp demo_location("sorella-space", "Sorella Space · Парк"),
    do:
      {"Москва, Парковая улица, 7", "Вход напротив парковой аллеи.",
       [
         {"Зал у парка", "06", 15, "Зал с естественным освещением для групповых тренировок."},
         {"Кабинет 1", "07", 1, "Камерное пространство для персональной работы с тренером."}
       ]}

  defp demo_location("anna-master", "Анна Соколова"),
    do:
      {"Москва, улица Покровка, 17", "Вход с улицы Покровки.",
       [
         {"Основной зал", "08", 1,
          "Персональная студия мобилити с ковриками, роллами и резинками."}
       ]}

  defp demo_location("pavel-master", "Павел Миронов"),
    do:
      {"Москва, улица Сущёвская, 21", "Вход со стороны Сущёвской улицы.",
       [
         {"Основной зал", "09", 1,
          "Персональное тренировочное пространство со свободными весами."}
       ]}

  defp demo_location(_, _), do: nil

  defp complete_location(owner, org, branch, key, {address, directions, rooms}) do
    {_, cover, _, description} = hd(rooms)
    room_logo = room_photo(cover)

    profile =
      missing_fields(branch, %{
        address: address,
        description: description <> " Посещение по предварительной записи.",
        landmarks: "Вход с улицы, рядом остановка общественного транспорта.",
        directions: directions <> " После входа следуйте к тренировочному залу.",
        map_url: "https://yandex.ru/maps/?text=" <> URI.encode_www_form(address),
        phone:
          case cover do
            image when image in ["01", "02"] -> "+74955553001"
            image when image in ["03", "06"] -> "+74955553002"
            "08" -> "+74955552003"
            "09" -> "+74955552004"
          end,
        opening_hours: demo_opening_hours(),
        logo_data: room_logo,
        media: Enum.map(rooms, fn {_, image, _, _} -> %{"data" => room_photo(image)} end)
      })

    profile =
      if key == "sorella-space" and branch.name == "Sorella Space · Центр" and
           branch.logo_data in [nil, "", room_logo] do
        logo = File.read!(Path.join(__DIR__, "demo_assets/sorella-logo.webp"))
        Map.put(profile, :logo_data, "data:image/webp;base64," <> Base.encode64(logo))
      else
        profile
      end

    {:ok, spaces} = Spaces.list_spaces(owner, org, branch.id, include_archived: true)

    drafts =
      for space <- Enum.reject(spaces, & &1.archived_at) do
        attrs =
          case Enum.find(rooms, &(elem(&1, 0) == space.name)) do
            {_, image, capacity, description} ->
              missing_fields(space, %{
                capacity: capacity,
                description: description,
                photos: [%{"data" => room_photo(image)}]
              })

            nil ->
              %{}
          end

        Map.put(attrs, :id, space.id)
      end

    attrs =
      if Enum.any?(drafts, &(map_size(&1) > 1)),
        do: Map.put(profile, :spaces, drafts),
        else: profile

    if attrs != %{} do
      {:ok, _} = Organizations.update_branch(owner, org, branch.id, attrs)
    end
  end

  defp complete_catalog(_, _, [], _, _, _), do: :ok

  defp complete_catalog(owner, org, [branch | _], key, service_name, image) do
    {:ok, categories} = Catalog.list_categories(owner, org)

    for category <- categories, category.name in ["Персональные занятия", "Групповые занятия"] do
      description =
        if category.name == "Персональные занятия",
          do: "Индивидуальные тренировки и консультации с инструктором.",
          else: "Групповые занятия по расписанию с ограниченным количеством участников."

      attrs = missing_fields(category, %{internal_description: description})
      complete_catalog_item(owner, org, branch, category, attrs)
    end

    {:ok, services} = Catalog.list_services(owner, org, with_photos: true)

    images =
      if key == "sorella-space" do
        @sorella_classes
        |> Enum.flat_map(fn {asset, personal, group, _, _} ->
          [{personal, asset}, {group, asset}]
        end)
        |> Map.new()
      else
        %{service_name => image, (service_name <> " в группе") => image}
      end
      |> Map.merge(%{
        "Персональная консультация" => image,
        "Персональная растяжка" => "stretching"
      })

    for service <- services, asset = images[service.name] do
      description =
        if service.service_type == "group",
          do:
            service.name <>
              " под руководством инструктора. Нагрузка адаптируется под уровень группы.",
          else: service.name <> " с индивидуальным подбором нагрузки, техники и темпа."

      attrs =
        missing_fields(service, %{
          public_description: description,
          preparation:
            "Возьмите удобную спортивную одежду и воду. Приходите за 10 минут до начала."
        })

      attrs =
        if service.photo_data in [nil, ""] and service.gallery in [nil, []],
          do: Map.put(attrs, :photo_data, photo("classes/" <> asset)),
          else: attrs

      complete_catalog_item(owner, org, branch, service, attrs)
    end
  end

  defp complete_catalog_item(_, _, _, _, attrs) when map_size(attrs) == 0, do: :ok

  defp complete_catalog_item(owner, org, branch, %{unified: true} = item, attrs) do
    {:ok, _} =
      Catalog.save_branch_item(
        owner,
        org,
        branch.id,
        item.__struct__,
        item.id,
        attrs,
        Repo.revision(item)
      )
  end

  defp complete_catalog_item(owner, org, _, %Catalog.Category{id: id}, attrs) do
    {:ok, _} = Catalog.update_category(owner, org, id, attrs)
  end

  defp complete_catalog_item(owner, org, _, %Catalog.Service{id: id}, attrs) do
    {:ok, _} = Catalog.update_service(owner, org, id, attrs)
  end

  defp complete_staff(owner, org, person, service, mode) do
    {:ok, staff} = Catalog.list_performers(owner, org, with_photos: true)

    known =
      if mode == "master",
        do: [person],
        else: ["Анна Киреева", "Игорь Белов", "Алёна Светлова", "Максим Смирнов"]

    for trainer <- staff, trainer.name in known do
      attrs =
        missing_fields(trainer, %{
          specialization: service,
          public_description:
            "Специализация — " <>
              String.downcase(service) <>
              ". Помогает освоить правильную технику и подобрать нагрузку с учётом целей клиента."
        })

      if attrs != %{} do
        {:ok, _} = Catalog.update_performer(owner, org, trainer.id, attrs)
      end
    end
  end

  defp missing_fields(record, defaults) do
    Map.filter(defaults, fn {field, _value} -> Map.get(record, field) in [nil, "", []] end)
  end

  # Older demos predate explicit spaces. Keep history and existing selections intact.
  defp complete_future_spaces(owner, org, branch, key, service_name) do
    migration_key = "branch-#{branch.id}-v1"

    {:ok, _} =
      OrganizationStorage.run(org, fn ->
        Command.run(
          org,
          "demo_space_fill",
          migration_key,
          branch.id,
          fn ->
            backfill_demo_spaces(owner, org, branch, key, service_name)
            {:ok, []}
          end,
          &{:ok, &1}
        )
      end)
  end

  defp backfill_demo_spaces(owner, org, branch, key, service_name) do
    now = DateTime.utc_now()
    {:ok, spaces} = Spaces.list_spaces(owner, org, branch.id)

    series_names =
      if key == "sorella-space" do
        group_names = Map.new(@sorella_classes, fn {asset, _, group, _, _} -> {asset, group} end)

        [
          "Йога и баланс в группе"
          | for(
              {location, staff} <- @sorella_team,
              branch.name == "Sorella Space · " <> location,
              {_, name, class, _, _, _} <- staff,
              do: group_names[class] <> " · " <> name
            )
        ]
      else
        [service_name <> " в группе"]
      end

    visit_keys =
      Enum.map(1..4, &"demo-visit-#{branch.id}-#{&1}") ++
        if(key == "sorella-space",
          do:
            for(
              {_, staff} <- @sorella_team,
              {portrait, _, _, _, _, _} <- staff,
              do: sorella_booking_key(portrait)
            ),
          else: []
        )

    {:ok, {sessions, visits}} =
      OrganizationStorage.run(org, fn ->
        series_ids =
          if Ritmica.Blocks.enabled?(org, :group_classes) do
            Repo.all(
              from(s in Series,
                where: s.branch_id == ^branch.id and s.kind == :group and s.name in ^series_names,
                group_by: s.name,
                select: min(s.id)
              )
            )
          else
            []
          end

        visit_ids =
          Repo.all(
            from(c in Command,
              where: c.operation == "book" and c.key in ^visit_keys,
              select: c.result
            )
          )
          |> Enum.flat_map(&Map.get(&1, "booking_ids", []))

        sessions =
          Repo.all(
            from(s in Session,
              join: series in Series,
              on: series.id == s.series_id,
              where:
                s.branch_id == ^branch.id and s.series_id in ^series_ids and is_nil(s.space_id) and
                  s.updated_at == s.inserted_at and
                  s.inserted_at < fragment("? + interval '1 minute'", series.inserted_at) and
                  is_nil(s.cancelled_at) and is_nil(s.attendance_closed_at) and s.starts_at > ^now,
              order_by: [s.starts_at, s.id],
              select: {s, series.kind}
            )
          )

        visits =
          Repo.all(
            from(b in Booking,
              where:
                b.branch_id == ^branch.id and b.id in ^visit_ids and b.revision == 1 and
                  is_nil(b.space_id) and is_nil(b.session_id) and
                  b.status == :confirmed and not b.payment_hold and b.starts_at > ^now,
              order_by: [b.starts_at, b.id]
            )
          )

        {:ok, {sessions, visits}}
      end)

    for {session, kind} <- sessions do
      available =
        Enum.find(spaces, fn space ->
          {:ok, [row]} =
            Groups.preview_existing_spaces(owner, org, branch.id, kind, [
              %{session | space_id: space.id}
            ])

          is_nil(row.error)
        end)

      if available do
        {:ok, _} =
          Groups.change_spaces(
            owner,
            org,
            branch.id,
            session.series_id,
            kind,
            %{session.id => %{space_id: available.id, updated_at: session.updated_at}},
            "demo-space-session-#{session.id}-#{DateTime.to_unix(session.updated_at, :microsecond)}"
          )
      end
    end

    for visit <- visits do
      row = %{
        branch_id: branch.id,
        service_id: visit.service_id,
        starts_at: visit.starts_at,
        ends_at: visit.ends_at,
        seats: visit.seats,
        buffer_before_minutes: visit.terms["buffer_before_minutes"] || 0,
        buffer_after_minutes: visit.terms["buffer_after_minutes"] || 0
      }

      if space = available_space(org, spaces, row, exclude_bookings: [visit.id]) do
        request =
          visit
          |> Map.take([:branch_id, :service_id, :performer_id, :starts_at])
          |> Map.put(:space_id, space.id)

        {:ok, _} =
          BookingEditor.update(
            owner,
            org,
            "demo-space-visit-#{visit.id}-#{visit.revision}",
            visit.id,
            visit.revision,
            visit.customer_id,
            request
          )
      end
    end
  end

  defp available_space(org, spaces, row, opts \\ []) do
    {:ok, space} =
      OrganizationStorage.run(org, fn ->
        {:ok,
         Enum.find(spaces, fn space ->
           [reviewed] = Availability.report(org, [Map.put(row, :space_id, space.id)], opts)
           is_nil(reviewed.error)
         end)}
      end)

    space
  end

  defp refresh_master_windows(owner, org, branch) do
    today = Calendar.local_date(DateTime.utc_now(), branch)
    now = DateTime.utc_now()
    initial_key = "demo-visit-#{branch.id}-1"
    refresh_prefix = "demo-windows-refresh-#{branch.id}-"

    {:ok, seed} =
      OrganizationStorage.run(org, fn ->
        future? =
          Repo.exists?(from(w in Window, where: w.branch_id == ^branch.id and w.ends_at > ^now))

        initial = Repo.get_by(Command, operation: "book", key: initial_key)

        last_refresh =
          Repo.one(
            from(c in Command,
              where: c.operation == "journal_windows" and like(c.key, ^(refresh_prefix <> "%")),
              select: max(c.key)
            )
          )

        seed =
          case initial do
            %{result: %{"booking_ids" => [id]}} when not future? ->
              if sample = Repo.get(Booking, id) do
                last_date =
                  if last_refresh,
                    do:
                      last_refresh
                      |> String.replace_prefix(refresh_prefix, "")
                      |> Date.from_iso8601!(),
                    else: Calendar.local_date(sample.inserted_at, branch)

                if Date.diff(today, last_date) >= 14 do
                  ids =
                    Repo.all(
                      from(o in Catalog.Offering,
                        join: s in Catalog.Service,
                        on: s.id == o.service_id,
                        where:
                          o.branch_id == ^branch.id and o.performer_id == ^sample.performer_id and
                            s.service_type == "individual",
                        select: s.id
                      )
                    )

                  {sample.performer_id, ids}
                end
              end

            _ ->
              nil
          end

        {:ok, seed}
      end)

    with {performer, [_ | _] = ids} <- seed do
      rows =
        for offset <- 1..14, day = Date.add(today, offset) do
          %{
            kind: :open,
            performer_id: performer,
            service_ids: ids,
            starts_at: at(branch, day, ~T[09:00:00]),
            ends_at: at(branch, day, ~T[18:00:00])
          }
        end

      {:ok, preview} = Windows.preview(owner, org, branch.id, rows)

      if Enum.all?(preview, &is_nil(&1.conflict)) do
        {:ok, _} =
          Windows.apply(
            owner,
            org,
            branch.id,
            rows,
            preview,
            refresh_prefix <> Date.to_iso8601(today)
          )
      end
    end
  end

  # Keep a sample visit in the upcoming week even when the initial seed dates are past.
  defp ensure_future_visit(owner, org, branch) do
    today = Calendar.local_date(DateTime.utc_now(), branch)
    now = DateTime.utc_now()
    key = "demo-upcoming-#{branch.id}-#{Date.to_iso8601(today)}"

    {:ok, sample} =
      OrganizationStorage.run(org, fn ->
        future? =
          Repo.exists?(
            from(b in Booking,
              where: b.branch_id == ^branch.id and b.status == :confirmed and b.starts_at > ^now
            )
          )

        seeded? =
          Repo.exists?(from(c in Command, where: c.operation == "book" and c.key == ^key))

        ids =
          from(c in Command,
            where: c.operation == "book" and c.key == ^"demo-visit-#{branch.id}-1",
            select: c.result
          )
          |> Repo.one()

        sample =
          case ids do
            %{"booking_ids" => [id]} when not future? and not seeded? -> Repo.get(Booking, id)
            _ -> nil
          end

        {:ok, sample}
      end)

    if sample do
      {:ok, spaces} = Spaces.list_spaces(owner, org, branch.id)

      selected =
        Enum.find_value(1..7, fn offset ->
          {:ok, %{slots: slots}} =
            Scheduling.availability(
              owner,
              org,
              branch.id,
              sample.service_id,
              Date.add(today, offset),
              sample.performer_id
            )

          Enum.find_value(slots, fn slot ->
            row =
              Map.merge(slot, %{
                branch_id: branch.id,
                service_id: sample.service_id,
                buffer_before_minutes: sample.terms["buffer_before_minutes"] || 0,
                buffer_after_minutes: sample.terms["buffer_after_minutes"] || 0
              })

            if space = available_space(org, spaces, row), do: {slot, space}
          end)
        end)

      with {slot, space} <- selected do
        {:ok, [_]} =
          Bookings.book(owner, org, key, sample.customer_id, [
            %{
              branch_id: branch.id,
              performer_id: sample.performer_id,
              service_id: sample.service_id,
              starts_at: slot.starts_at,
              space_id: space.id,
              admin_space_required: true
            }
          ])
      end
    end
  end

  # Only expand untouched defaults. Subsequent demo starts preserve owner edits.
  defp prepare_spaces(owner, org, branch) do
    {:ok, spaces} = Ritmica.Spaces.list_spaces(owner, org, branch.id, include_archived: true)

    with [%{name: "Основной зал", id: id}] <- spaces,
         "Sorella Space · " <> location <- branch.name,
         true <- location in ["Центр", "Парк"] do
      center = location == "Центр"
      main = %{id: id, name: if(center, do: "Большой зал", else: "Зал у парка"), capacity: 15}
      cabinet = %{name: "Кабинет 1", capacity: 1, color: "#aa7942"}
      shared = %{name: "Зона пилатеса", mode: :shared, capacity: 6, color: "#498269"}
      rows = if center, do: [main, shared, cabinet], else: [main, cabinet]
      {:ok, _} = Organizations.update_branch(owner, org, branch.id, %{spaces: rows})
    end
  end

  defp expand_sorella do
    with %Organization{id: org} <-
           Repo.get_by(Organization, creation_key: "sorella-space", mode: :pro),
         %OwnerSetup{setup_owner_id: owner} when is_integer(owner) <- Repo.get(OwnerSetup, org) do
      {:ok, branches} = Organizations.list_branches(owner, org)
      Enum.each(branches, &prepare_spaces(owner, org, &1))

      {:ok, pending} =
        OrganizationStorage.run(org, fn ->
          # The booking command survives changes to the trainer's demo login.
          pending =
            for {location, staff} <- @sorella_team,
                branch <- branches,
                branch.name == "Sorella Space · " <> location,
                {portrait, _name, _class, _weekdays, _start, _bio} = trainer <- staff,
                email = "sorella.coach#{portrait}@example.test",
                is_nil(Repo.get_by(Credential, [address: email], prefix: "public")),
                is_nil(
                  Repo.get_by(Command,
                    organization_id: org,
                    operation: "book",
                    key: sorella_booking_key(portrait)
                  )
                ) do
              {branch, trainer, email}
            end

          {:ok, pending}
        end)

      if pending != [] do
        services = sorella_services(owner, org)

        for {branch, {_, _, class, _, _, _} = trainer, email} <- pending do
          add_sorella_trainer(owner, branch, trainer, email, Map.fetch!(services, class))
        end
      end

      if center = Enum.find(branches, &(&1.name == "Sorella Space · Центр")) do
        prepare_space_examples(owner, center)
      end

      if park = Enum.find(branches, &(&1.name == "Sorella Space · Парк")) do
        prepare_park_example(owner, park)
      end
    end
  end

  defp prepare_park_example(owner, branch) do
    org = branch.organization_id
    key = "demo-sorella-park-space-v1"

    {:ok, seeded?} =
      OrganizationStorage.run(org, fn ->
        {:ok,
         Repo.exists?(
           from(c in Command,
             where:
               c.organization_id == ^org and c.operation == "create_work_schedule_entry" and
                 c.key == ^key
           )
         )}
      end)

    unless seeded? do
      {:ok, spaces} = Spaces.list_spaces(owner, org, branch.id)
      {:ok, trainers} = Catalog.list_performers(owner, org)
      {:ok, services} = Catalog.list_services(owner, org)
      today = Calendar.local_date(DateTime.utc_now(), branch)
      tuesday = Date.add(today, Integer.mod(1 - Date.day_of_week(today), 7) + 1)

      with %{id: space} <- Enum.find(spaces, &(&1.name == "Кабинет 1")),
           %{id: trainer} <- Enum.find(trainers, &(&1.name == "Елена Крылова")),
           %{id: service} <- Enum.find(services, &(&1.name == "Пилатес на реформере")) do
        {:ok, [_]} =
          Groups.create_work_schedule_entry(
            owner,
            org,
            branch.id,
            service,
            %{
              performer_id: trainer,
              space_id: space,
              starts_at: at(branch, tuesday, ~T[14:15:00]),
              ends_at: at(branch, tuesday, ~T[15:10:00]),
              public_booking_mode: :hidden
            },
            nil,
            :later,
            key
          )
      end
    end
  end

  defp prepare_space_examples(owner, branch) do
    org = branch.organization_id
    key = "demo-sorella-spaces-v1"

    {:ok, seeded?} =
      OrganizationStorage.run(org, fn ->
        {:ok,
         Repo.exists?(
           from(c in Command,
             where: c.organization_id == ^org and c.operation == "book" and c.key == ^key
           )
         )}
      end)

    unless seeded? do
      {:ok, spaces} = Spaces.list_spaces(owner, org, branch.id)
      rooms = Map.new(spaces, &{&1.name, &1})
      {:ok, staff} = Catalog.list_performers(owner, org)
      {:ok, services} = Catalog.list_services(owner, org)
      people = Map.new(staff, &{&1.name, &1})
      offers = Map.new(services, &{&1.name, &1})

      shared = rooms["Зона пилатеса"]
      big = rooms["Большой зал"]
      cabinet = rooms["Кабинет 1"]

      if shared && big && cabinet do
        today = Calendar.local_date(DateTime.utc_now(), branch)
        tuesday = Date.add(today, Integer.mod(1 - Date.day_of_week(today), 7) + 1)
        another_tuesday = Date.add(tuesday, 7)
        first = at(branch, tuesday, ~T[14:00:00])
        group = offers["Пилатес на реформере в группе"]

        {:ok, %{sessions: [first_session | _]}} =
          Scheduling.create_series(owner, org, branch.id, group.id, %{
            name: "Пилатес · серия в двух залах",
            sessions: [
              %{
                starts_at: first,
                performer_id: people["Ирина Коваль"].id,
                space_id: shared.id,
                capacity: 4
              },
              %{
                starts_at: at(branch, another_tuesday, ~T[14:00:00]),
                performer_id: people["Ирина Коваль"].id,
                space_id: big.id,
                capacity: 4
              }
            ]
          })

        {:ok, customer} =
          Customers.create(owner, org, branch.id, %{
            name: "Мария · демонстрация пространств",
            phone: "+79995559990"
          })

        {:ok, group_customer} =
          Customers.create(owner, org, branch.id, %{
            name: "Ольга · демонстрация пространств",
            phone: "+79995559991"
          })

        {:ok, [_]} =
          Bookings.book(owner, org, key <> "-group", group_customer.id, [
            %{branch_id: branch.id, session_id: first_session.id}
          ])

        {:ok, [_]} =
          Bookings.book(owner, org, key, customer.id, [
            %{
              branch_id: branch.id,
              performer_id: people["Софья Левина"].id,
              service_id: offers["Пилатес на коврике"].id,
              starts_at: first,
              space_id: shared.id
            }
          ])

        strength = offers["Тренировка с гантелями"]

        {:ok, [_]} =
          Groups.create_work_schedule_entry(
            owner,
            org,
            branch.id,
            strength.id,
            %{
              performer_id: people["Артём Петров"].id,
              starts_at: at(branch, tuesday, ~T[14:15:00]),
              ends_at: at(branch, tuesday, ~T[15:05:00]),
              space_id: shared.id,
              public_booking_mode: :hidden
            },
            nil,
            :later,
            key <> "-without-customer"
          )

        {:ok, [_]} =
          Groups.create_work_schedule_entry(
            owner,
            org,
            branch.id,
            strength.id,
            %{
              performer_id: people["Артём Петров"].id,
              starts_at: at(branch, tuesday, ~T[15:15:00]),
              ends_at: at(branch, tuesday, ~T[16:05:00]),
              space_id: cabinet.id,
              public_booking_mode: :hidden
            },
            customer.id,
            :later,
            key <> "-with-customer"
          )

        closure = %{
          starts_at: at(branch, tuesday, ~T[14:00:00]),
          ends_at: at(branch, tuesday, ~T[14:45:00]),
          reason: "Подготовка оборудования"
        }

        rows =
          Enum.map(spaces, fn room ->
            if room.id == cabinet.id,
              do: %{id: room.id, closures: room.closures ++ [closure]},
              else: %{id: room.id}
          end)

        {:ok, _} = Organizations.update_branch(owner, org, branch.id, %{spaces: rows})
      end
    end
  end

  defp sorella_services(owner, org) do
    {:ok, services} = Catalog.list_services(owner, org, with_photos: true)
    {:ok, categories} = Catalog.list_categories(owner, org)

    [individual, group] =
      for {name, format} <- [
            {"Персональные занятия", "individual"},
            {"Групповые занятия", "group"}
          ] do
        case Enum.find(categories, &(&1.name == name)) do
          nil ->
            {:ok, category} = Catalog.create_category(owner, org, %{name: name, format: format})
            category

          category ->
            category
        end
      end

    Map.new(@sorella_classes, fn {image, title, group_title, minutes, capacity} ->
      common = %{duration_minutes: minutes, photo_data: photo("classes/" <> image)}

      personal =
        sorella_service(owner, org, services, title, Map.put(common, :category_id, individual.id))

      group_class =
        sorella_service(
          owner,
          org,
          services,
          group_title,
          Map.merge(common, %{category_id: group.id, service_type: "group", capacity: capacity})
        )

      {image, {personal, group_class}}
    end)
  end

  defp sorella_service(owner, org, services, name, attrs) do
    case Enum.find(services, &(&1.name == name)) do
      nil ->
        {:ok, service} = Catalog.create_service(owner, org, Map.put(attrs, :name, name))
        service

      %{id: id, photo_data: nil, gallery: gallery} when gallery in [nil, []] ->
        {:ok, service} = Catalog.update_service(owner, org, id, %{photo_data: attrs.photo_data})
        service

      service ->
        service
    end
  end

  defp add_sorella_trainer(
         owner,
         branch,
         {portrait, name, _class, weekdays, starts_at, bio},
         email,
         {personal, group}
       ) do
    org = branch.organization_id

    {:ok, trainer} =
      Catalog.create_performer(owner, org, %{
        name: name,
        position: "Тренер",
        specialization: personal.name,
        public_description: bio,
        photo_data: photo("team/" <> portrait)
      })

    {:ok, _} = Catalog.assign_performer(owner, org, branch.id, trainer.id)

    {:ok, _} =
      Identity.create_staff(owner, org, email, name, :performer, [branch.id], @password,
        performer_id: trainer.id
      )

    for {service, price} <- [{personal, 190_000}, {group, @sorella_group_price}] do
      {:ok, _} =
        Catalog.put_offering(owner, org, branch.id, trainer.id, service.id, %{
          price_minor: price,
          public: true
        })
    end

    for weekday <- weekdays do
      {:ok, _} =
        Scheduling.save_rule(owner, org, branch.id, trainer.id, %{
          weekday: weekday,
          kind: :shift,
          starts_at: starts_at,
          ends_at: Time.add(starts_at, 7, :hour)
        })
    end

    today = Calendar.local_date(DateTime.utc_now(), branch)

    days =
      today
      |> Date.range(Date.add(today, 13))
      |> Enum.filter(&(Date.day_of_week(&1) in weekdays))

    {:ok, [hall | _] = spaces} = Spaces.list_spaces(owner, org, branch.id)
    cabinet = Enum.find(spaces, hall, &(&1.name == "Кабинет 1"))

    {:ok, %{sessions: sessions}} =
      Scheduling.create_series(owner, org, branch.id, group.id, %{
        name: group.name <> " · " <> name,
        sessions:
          Enum.map(days, fn day ->
            %{
              starts_at: at(branch, day, Time.add(starts_at, 3, :hour)),
              performer_id: trainer.id,
              capacity: group.capacity,
              space_id: hall.id
            }
          end)
      })

    {:ok, customer} =
      Customers.create(owner, org, branch.id, %{
        name: "Демо-клиент " <> portrait,
        phone: "+120255501" <> portrait
      })

    appointment_day = Enum.find(days, &Date.after?(&1, today))

    group_session =
      Enum.find(sessions, &Date.after?(Calendar.local_date(&1.starts_at, branch), today))

    {:ok, [_, _]} =
      Bookings.book(owner, org, sorella_booking_key(portrait), customer.id, [
        %{
          branch_id: branch.id,
          performer_id: trainer.id,
          service_id: personal.id,
          starts_at:
            at(
              branch,
              appointment_day,
              if(portrait == "08", do: ~T[18:15:00], else: Time.add(starts_at, 1, :hour))
            ),
          space_id: cabinet.id
        },
        %{branch_id: branch.id, session_id: group_session.id}
      ])
  end

  defp sorella_booking_key(portrait), do: "demo-sorella-visits-" <> portrait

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
            phone: "+7495555300#{index}",
            opening_hours: demo_opening_hours()
          })
      end
    end

    {:ok, branches} = Organizations.list_branches(owner, id)

    group_price = if key == "sorella-space", do: @sorella_group_price, else: 120_000

    for {branch, number} <- Enum.with_index(branches, 1) do
      if branch.active_space_count == 0 do
        {:ok, _} =
          Organizations.update_branch(owner, id, branch.id, %{spaces: [Spaces.default_attrs()]})
      end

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
            price_minor: if(service == group, do: group_price, else: 190_000),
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
    {:ok, [room | _]} = Spaces.list_spaces(owner, org, b.id)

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
              %{
                starts_at: at(b, day, ~T[16:00:00]),
                performer_id: p.id,
                capacity: 6,
                space_id: room.id
              }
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
              starts_at: at(b, Enum.at(days, i - 1), ~T[10:00:00]),
              space_id: room.id
            }
          ])

        if i <= 2, do: {:ok, _} = Payments.charge(owner, org, key <> "-cash", [visit], :cash)
        c
      end

    {:ok, [pass]} =
      BenefitTypes.save(
        owner,
        org,
        b.id,
        "demo-pass-#{b.id}",
        %{name: "4 занятия · " <> b.name, kind: :pass, currency: "RUB", price_minor: 680_000},
        %{visits: 4, service_id: hd(services).id},
        [],
        nil,
        :new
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
      BenefitTypes.save(
        owner,
        org,
        b.id,
        "demo-gift-#{b.id}",
        %{
          name: "Сертификат · " <> b.name,
          kind: :certificate,
          currency: "RUB",
          nominal_minor: 300_000
        },
        %{expires_on: nil, partial: true, combine: false},
        [],
        nil,
        :new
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

  defp room_photo(image) do
    asset =
      case image do
        image when image in ["01", "04"] -> "reformer"
        image when image in ["02", "05"] -> "mat-pilates"
        "03" -> "hatha-yoga"
        "06" -> "barre"
        image when image in ["07", "08"] -> "stretching"
        "09" -> "strength"
      end

    photo("classes/" <> asset)
  end

  defp demo_opening_hours,
    do: %{"days" => ~w(1 2 3 4 5 6 7), "from" => "07:00", "to" => "22:00"}
end

Application.put_env(:ritmica, :workplace_sms_adapter, RitmicaDemo.SMS)
Application.put_env(:ritmica, :mail_adapter, RitmicaDemo.Mail)
Application.put_env(:ritmica, :site_address_verifier, RitmicaDemo.Address)
Application.put_env(:ritmica, :demo_home, true)
{:ok, _} = Application.ensure_all_started(:ritmica)
{:ok, booking_path} = RitmicaDemo.Fixtures.prepare()

if Ritmica.Media.Storage.configured?() do
  Oban.insert!(Ritmica.Media.Backfill.new(%{}))
end

if System.get_env("RITMICA_DEMO_CONTAINER") == "1" do
  File.write!("/tmp/ritmica-demo-ready", booking_path || "")
end

IO.puts("Демо готово: http://127.0.0.1:4000/admin")

if booking_path, do: IO.puts("Sorella Space · Центр: http://127.0.0.1:4000#{booking_path}")
