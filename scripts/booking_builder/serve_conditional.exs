# Isolated browser acceptance. Provider responses are generated on the local stand.
defmodule Ritmica.ConditionalFixtureLogin do
  def configured?(_, method), do: method == :call

  def start(:call, _, _, _, _),
    do: {:ok, %{}, %{action: "call", numbers: ["+78005550100"]}}

  def verify(:call, _, _, _), do: {:ok, :confirmed}
end

defmodule Ritmica.ConditionalFixturePayments do
  alias Ritmica.Payments.YooKassa

  def create(:payment, store, reference, payload) do
    external_id = "fixture-" <> reference

    data = %{
      "id" => external_id,
      "status" => "pending",
      "test" => true,
      "amount" => payload["amount"],
      "recipient" => %{"account_id" => store.account_ref},
      "metadata" => %{"ritmica_attempt" => reference},
      "confirmation" => %{
        "confirmation_url" => "https://checkout.example.test/" <> external_id
      }
    }

    File.write!(fixture_file(external_id), Jason.encode!(data))
    {:ok, data}
  end

  def fetch(:payment, _, "fixture-" <> _ = external_id) do
    with {:ok, json} <- File.read(fixture_file(external_id)), do: Jason.decode(json)
  end

  def event(payload), do: YooKassa.event(payload)

  defp fixture_file(external_id),
    do: Path.join(System.fetch_env!("BOOKING_CONDITIONAL_DIR"), external_id <> ".json")
end

defmodule Ritmica.ConditionalFixtureMail do
  def deliver(%{address: address, id: id, text: text}) do
    if address == "stage6-owner@example.test" do
      File.write!(Path.join(System.fetch_env!("BOOKING_CONDITIONAL_DIR"), "owner-code"), text)
    end

    {:accepted, "booking-conditional-#{id}"}
  end
end

Application.put_env(:ritmica, :client_login_adapter, Ritmica.ConditionalFixtureLogin)

Application.put_env(:ritmica, :payment_adapters, %{
  "conditional_fixture" => Ritmica.ConditionalFixturePayments
})

Application.put_env(:ritmica, :mail_adapter, Ritmica.ConditionalFixtureMail)
Application.put_env(:ritmica, :site_address_verifier, Ritmica.TestSiteAddressVerifier)
Code.require_file("serve.exs", __DIR__)

import Ritmica.SchedulingFixtures
import Ritmica.TestFixtures, only: [publish_site: 3]

alias Ritmica.{Catalog, Organizations, Payments, Publication, Workplace}
alias Ritmica.Publication.{ConditionalPaths, IndividualScenario}

dir = System.fetch_env!("BOOKING_CONDITIONAL_DIR")

unless File.exists?(Path.join(dir, "fixture.json")) do
  studio = studio("booking-conditional")
  public!(studio)

  {:ok, _} =
    Organizations.set_blocks(studio.operator.id, studio.org.id, [
      :online_booking,
      :group_classes,
      :payments,
      :passes_and_gift_cards
    ])

  {:ok, _} = Workplace.provision_address(studio.owner.id, "stage6-owner@example.test")
  trainer = performer(studio, "Анна")
  shift(studio, trainer)

  %{sessions: [first]} = series(studio, trainer, [moment(studio, ~T[10:00:00])], 2)

  {:ok, paid} =
    Catalog.create_service(studio.owner.id, studio.org.id, %{
      name: "Пилатес с предоплатой",
      category_id: studio.service.category_id,
      duration_minutes: 30
    })

  paid_studio = %{studio | service: paid}
  offer(paid_studio, trainer, studio.branch)
  %{sessions: [second]} = series(paid_studio, trainer, [moment(studio, ~T[11:00:00])], 2)
  {:ok, _} = Publication.save_draft(studio.owner.id, studio.org.id, %{})
  {:ok, _} = publish_site(studio.operator, studio.owner, studio.org)

  {:ok, store} =
    Payments.register_store(studio.operator.id, studio.org.id, %{
      provider: "conditional_fixture",
      account_ref: "123",
      mode: :test,
      secret_ref: "RITMICA_PAYMENT_SECRET_CONDITIONAL"
    })

  {:ok, _} = Payments.set_store_active(studio.operator.id, studio.org.id, store.id, true)
  {:ok, _} = Payments.set_prepaid(studio.owner.id, studio.org.id, paid.id, %{store_id: store.id})

  add_form = fn slug, kind, service, verified ->
    {:ok, form} =
      Publication.create_form(studio.owner.id, studio.org.id, %{
        "name" => slug,
        "slug" => slug,
        "type" => "custom"
      })

    content = %{
      "contact_required" => verified,
      "conditional" =>
        Map.merge(ConditionalPaths.defaults(), %{
          "kind" => kind,
          "max_seats" => 2,
          "group_layout" => "week"
        }),
      "individual" =>
        Map.merge(IndividualScenario.defaults(), %{
          "service_mode" => "fixed",
          "service_id" => service.id
        }),
      "consents" => [
        %{
          "purpose" => "booking",
          "version" => "2026-12",
          "required" => true,
          "text" => "Условия записи"
        },
        %{
          "purpose" => "analytics",
          "version" => "2026-12",
          "required" => false,
          "text" => "Согласие на аналитику"
        }
      ]
    }

    {:ok, draft} =
      Publication.save_draft(studio.owner.id, studio.org.id, form.id, content, form.revision)

    {:ok, _} =
      Publication.mark_ready(studio.owner.id, studio.org.id, form.id, draft.revision, nil)

    {:ok, live} =
      Publication.publish(studio.operator.id, studio.org.id, form.id, draft.revision, slug)

    %{id: form.id, version: live.version, path: "/public/#{studio.org.slug}/f/#{slug}"}
  end

  mixed = add_form.("mixed", "mixed", studio.service, false)
  payment = add_form.("payment", "group", paid, true)

  File.write!(
    Path.join(dir, "fixture.json"),
    Jason.encode!(%{
      org: studio.org.id,
      branch: studio.branch.id,
      day: studio.day,
      first: first.id,
      second: second.id,
      webhook: "/payments/webhooks/#{store.webhook_token}",
      mixed: mixed,
      payment: payment
    })
  )
end
