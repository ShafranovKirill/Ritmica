defmodule RitmicaDemo.Sorella do
  @moduledoc false

  alias Ritmica.{Catalog, Identity, Organizations, Repo, Scheduling}
  alias Ritmica.Organizations.Organization
  alias Ritmica.Scheduling.Calendar

  @slug "sorella-space-demo"
  @assets Path.join(__DIR__, "demo_assets/sorella")

  @staff [
    {"Анна Соколова", "Тренер по пилатесу на реформере"},
    {"Вера Орлова", "Тренер по пилатесу"},
    {"Мария Белова", "Инструктор по йоге"},
    {"Дарья Волкова", "Тренер по стретчингу"},
    {"Юлия Рыжова", "Тренер по barre"},
    {"Ольга Морозова", "Фитнес-тренер"},
    {"Елена Крылова", "Тренер по пилатесу"},
    {"Артём Петров", "Фитнес-тренер"},
    {"Никита Лебедев", "Тренер по стретчингу"},
    {"Максим Смирнов", "Инструктор по движению"}
  ]

  @classes [
    {"Пилатес на реформере", "reformer", 55, 190_000, ~T[10:00:00]},
    {"Пилатес на коврике", "mat-pilates", 50, 130_000, ~T[11:15:00]},
    {"Хатха-йога", "hatha-yoga", 60, 140_000, ~T[12:30:00]},
    {"Стретчинг", "stretching", 50, 130_000, ~T[14:00:00]},
    {"Barre", "barre", 50, 150_000, ~T[15:15:00]},
    {"Тренировка с гантелями", "strength", 50, 150_000, ~T[16:30:00]}
  ]

  def prepare(operator, owner) do
    unless Repo.get_by(Organization, slug: @slug) do
      {:ok, org} =
        Organizations.create(operator, @slug, %{name: "Sorella Space", slug: @slug}, %{
          name: "Sorella Space в Орле",
          time_zone: "Europe/Moscow"
        })

      {:ok, invitation} = Identity.invite(operator, org.id, owner, :owner, [])
      {:ok, _} = Identity.accept_invitation(owner, invitation.token)
      {:ok, [branch]} = Organizations.list_branches(owner, org.id)
      {:ok, _} = Organizations.set_blocks(operator, org.id, Organization.block_keys())
      {:ok, category} = Catalog.create_category(owner, org.id, %{name: "Групповые занятия"})

      staff =
        for {{name, position}, index} <- Enum.with_index(@staff, 1) do
          file = index |> Integer.to_string() |> String.pad_leading(2, "0")

          {:ok, person} =
            Catalog.create_performer(owner, org.id, %{
              name: name,
              position: position,
              photo_data: photo("team", file)
            })

          {:ok, _} = Catalog.assign_performer(owner, org.id, branch.id, person.id)
          person
        end

      day = Date.add(Calendar.local_date(DateTime.utc_now(), branch), 1)

      for {{name, file, minutes, price, time}, trainer} <- Enum.zip(@classes, staff) do
        {:ok, service} =
          Catalog.create_service(owner, org.id, %{
            category_id: category.id,
            name: name,
            duration_minutes: minutes,
            photo_data: photo("classes", file)
          })

        {:ok, _} =
          Catalog.put_offering(owner, org.id, branch.id, trainer.id, service.id, %{
            price_minor: price,
            public: true
          })

        {:ok, _} =
          Scheduling.save_rule(owner, org.id, branch.id, trainer.id, %{
            weekday: Date.day_of_week(day),
            kind: :shift,
            starts_at: ~T[09:00:00],
            ends_at: ~T[19:00:00]
          })

        [start] = Calendar.local_times(day, time, branch)

        {:ok, _} =
          Scheduling.create_series(owner, org.id, branch.id, service.id, %{
            name: name,
            sessions: [%{starts_at: start, performer_id: trainer.id, capacity: 4}]
          })
      end
    end
  end

  defp photo(directory, name) do
    image = File.read!(Path.join([@assets, directory, name <> ".webp"]))
    "data:image/webp;base64," <> Base.encode64(image)
  end
end
