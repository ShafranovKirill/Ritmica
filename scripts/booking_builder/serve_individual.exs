# Local browser acceptance. The test mailbox is a file in a private directory.
defmodule Ritmica.IndividualFixtureMail do
  def deliver(%{address: address, id: id, text: text}) do
    if address == "stage5-owner@example.test" do
      File.write!(Path.join(System.fetch_env!("BOOKING_INDIVIDUAL_DIR"), "owner-code"), text)
    end

    {:accepted, "booking-individual-#{id}"}
  end
end

port = System.fetch_env!("BOOKING_HTTP_PORT")
Application.put_env(:ritmica, :mail_adapter, Ritmica.IndividualFixtureMail)

Application.put_env(
  :ritmica,
  RitmicaWeb.Endpoint,
  Keyword.put(Application.fetch_env!(:ritmica, RitmicaWeb.Endpoint), :check_origin, [
    "http://127.0.0.1:#{port}"
  ])
)

Code.require_file("serve.exs", __DIR__)

import Ritmica.SchedulingFixtures
import Ritmica.TestFixtures, only: [add_branch: 2, publish_site: 3]
alias Ritmica.{Catalog, Publication, Repo, Workplace}
alias Ritmica.Publication.IndividualScenario
alias Ritmica.Scheduling.Calendar

Application.put_env(:ritmica, :site_address_verifier, Ritmica.TestSiteAddressVerifier)
dir = System.fetch_env!("BOOKING_INDIVIDUAL_DIR")
fixture = Path.join(dir, "fixture.json")

unless File.exists?(fixture) do
  s = studio("booking-individual")
  public!(s)
  {:ok, _} = Workplace.provision_address(s.owner.id, "stage5-owner@example.test")

  s = %{
    s
    | branch: Repo.update!(Ecto.Changeset.change(s.branch, name: "Арбат", address: "Арбат, 14"))
  }

  anna = performer(s, "Анна")
  ira = performer(s, "Ира")
  second = add_branch(s, "Сокол")
  offer(s, ira, second)

  {:ok, _} =
    Catalog.update_performer(s.owner.id, s.org.id, anna.id, %{
      public_description: "Персональные тренировки",
      specialization: "Пилатес",
      position: "Тренер"
    })

  shift(s, anna, %{weekday: nil, day: s.day, starts_at: ~T[09:45:00], ends_at: ~T[10:45:00]})
  shift(s, anna, %{weekday: nil, day: s.day, starts_at: ~T[12:00:00], ends_at: ~T[15:00:00]})
  shift(s, ira, %{weekday: nil, day: s.day, starts_at: ~T[12:00:00], ends_at: ~T[15:00:00]})
  shift(s, ira, %{}, second)
  tomorrow = Date.add(Calendar.local_date(DateTime.utc_now(), s.branch), 1)
  shift(s, anna, %{weekday: nil, day: tomorrow, starts_at: ~T[10:00:00], ends_at: ~T[12:00:00]})

  {:ok, longer} =
    Catalog.create_service(s.owner.id, s.org.id, %{
      name: "Длинная тренировка",
      category_id: s.service.category_id,
      duration_minutes: 60,
      buffer_before_minutes: 15,
      buffer_after_minutes: 15
    })

  offer(%{s | service: longer}, anna, s.branch)
  {:ok, _} = Publication.save_draft(s.owner.id, s.org.id, %{})
  {:ok, _} = publish_site(s.operator, s.owner, s.org)

  common = %{"branch_ids" => [s.branch.id, second.id], "type" => "custom"}

  {:ok, form} =
    Publication.create_form(
      s.owner.id,
      s.org.id,
      Map.merge(common, %{
        "name" => "Начать со времени",
        "slug" => "time-first"
      })
    )

  scenario =
    Map.merge(IndividualScenario.defaults(), %{
      "format" => "steps",
      "order" => ~w(time service performer),
      "labels" => %{
        "time" => "Найдите время",
        "service" => "Выберите тренировку",
        "performer" => "Выберите тренера"
      }
    })

  fields = Publication.defaults()["fields"] ++ [%{"key" => "comment", "required" => true}]

  {:ok, _} =
    Publication.save_draft(
      s.owner.id,
      s.org.id,
      form.id,
      %{
        "individual" => scenario,
        "fields" => fields
      },
      1
    )

  {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, form.id, 2, nil)
  {:ok, live} = Publication.publish(s.operator.id, s.org.id, form.id, 2, "time-first")

  {:ok, menu} =
    Publication.create_form(
      s.owner.id,
      s.org.id,
      Map.merge(common, %{
        "name" => "Меню записи",
        "slug" => "menu"
      })
    )

  links = %{
    "anna" => %{"mode" => "fixed", "branch_id" => s.branch.id, "performer_id" => anna.id},
    "second" => %{"mode" => "suggest", "branch_id" => second.id}
  }

  {:ok, _} =
    Publication.save_draft(
      s.owner.id,
      s.org.id,
      menu.id,
      %{
        "individual" =>
          Map.merge(IndividualScenario.defaults(), %{
            "links" => links,
            "excluded_any_ids" => [ira.id],
            "performer_caption" => "position",
            "branch_locations" => %{
              to_string(s.branch.id) => %{"lat" => 55.752, "lon" => 37.594},
              to_string(second.id) => %{"lat" => 55.806, "lon" => 37.515}
            }
          })
      },
      1
    )

  {:ok, _} = Publication.mark_ready(s.owner.id, s.org.id, menu.id, 2, nil)
  {:ok, _} = Publication.publish(s.operator.id, s.org.id, menu.id, 2, "menu")

  File.write!(
    fixture,
    Jason.encode!(%{
      org: s.org.id,
      form: form.id,
      version: live.version,
      menu: menu.id,
      branch: s.branch.id,
      anna: anna.id,
      ira: ira.id,
      longer: longer.id,
      day: s.day,
      slug: s.org.slug
    })
  )
end
