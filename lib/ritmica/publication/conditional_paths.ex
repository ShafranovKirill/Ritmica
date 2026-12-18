defmodule Ritmica.Publication.ConditionalPaths do
  @moduledoc false

  alias Ritmica.Scheduling.PublicSessions

  alias Ritmica.{ClientLogin, Payments}
  alias Ritmica.Publication.{Branding, IndividualScenario, PublishedForm}
  defdelegate error_message(reason), to: Ritmica.Publication.PathMessages
  defdelegate session_rows(org, branch, first, last, offers, now, phone), to: PublicSessions

  @defaults %{
    "kind" => "individual",
    "group_layout" => "list",
    "show_phone" => false,
    "max_seats" => 1,
    "max_dates" => 1,
    "pass_mode" => "standard",
    "pass_shop_url" => nil
  }

  def defaults, do: @defaults
  def settings(content), do: Map.merge(@defaults, content["conditional"] || %{})

  def valid?(nil), do: true

  def valid?(%{} = settings) do
    Map.keys(settings) -- Map.keys(@defaults) == [] and
      settings["kind"] in ~w(individual group mixed) and
      settings["group_layout"] in ~w(list week) and
      Map.get(settings, "show_phone", false) in [true, false] and
      is_integer(settings["max_dates"]) and settings["max_dates"] in 1..10 and
      is_integer(settings["max_seats"]) and settings["max_seats"] in 1..100 and
      settings["pass_mode"] in ~w(standard optional required) and
      valid_shop_url?(settings["pass_shop_url"])
  end

  def valid?(_), do: false

  defp valid_shop_url?(nil), do: true

  defp valid_shop_url?(url) when is_binary(url) and byte_size(url) <= 500,
    do:
      String.valid?(url) and PublishedForm.safe_url?(url) and
        not is_nil(PublishedForm.origin_of(url))

  defp valid_shop_url?(_), do: false

  def kind(%{"form_type" => "classic"}), do: "individual"
  def kind(%{"form_type" => "custom"} = content), do: settings(content)["kind"]

  def kind(content) do
    case content["paths"] do
      ["group_schedule" | _] -> "group"
      paths -> if "group_schedule" in paths, do: "mixed", else: "individual"
    end
  end

  def group?(content), do: kind(content) in ~w(group mixed)
  def individual?(content), do: kind(content) in ~w(individual mixed)

  def pass_mode(%{"form_type" => "custom"} = content), do: settings(content)["pass_mode"]
  def pass_mode(_), do: "standard"

  def policies(org, _content, offers) do
    ids =
      for offer <- offers,
          offer.price_minor > 0 or offer.service[:prepayment_required],
          uniq: true,
          do: offer.service.id

    Payments.public_policies(org, ids)
  end

  def release(org, %{"form_type" => "custom", "conditional" => %{}} = content, offers) do
    methods = PublishedForm.available_login_methods(org.id, content)

    cond do
      group?(content) and :group_classes not in org.enabled_blocks ->
        {:error, :group_module_required}

      group?(content) and offers == [] ->
        {:error, :booking_group_catalog_empty}

      group?(content) and settings(content)["show_phone"] and
          not phone_contact?(content["theme"]) ->
        {:error, :booking_phone_contact_required}

      content["contact_required"] and Enum.all?(methods, &(&1 in ~w(guest email))) ->
        {:error, :booking_login_unavailable}

      Enum.any?(content["fields"], &(&1["key"] == "email" and &1["required"] == true)) and
          not ClientLogin.configured?(org.id, "email") ->
        {:error, :booking_email_unavailable}

      pass_mode(content) != "standard" and :passes_and_gift_cards not in org.enabled_blocks ->
        {:error, :booking_pass_module_required}

      pass_mode(content) == "required" and Enum.all?(methods, &(&1 == "guest")) ->
        {:error, :booking_pass_login_required}

      pass_mode(content) != "required" and
          Enum.any?(policies(org.id, content, offers), &(not &1.available)) ->
        {:error, :booking_payment_unavailable}

      true ->
        :ok
    end
  end

  def release(_, _, _), do: :ok

  defp phone_contact?(theme) do
    value = theme["contacts"]

    not is_nil(Branding.phone_href(theme["phone"])) or
      (is_binary(value) and String.trim(value) != "")
  end

  def group_offers(content, offers, branch) do
    Enum.filter(offers, &(&1.branch.id == branch and IndividualScenario.allows?(content, &1)))
  end

  def booking_branches(org, content, offers) do
    if content["form_type"] == "custom" and group?(content) and
         :group_classes in org.enabled_blocks do
      grouped = for offer <- offers, offer.service.service_type == "group", do: offer.branch.id
      branch_ids = (offers |> Enum.map(& &1.branch.id) |> Enum.uniq()) -- Enum.uniq(grouped)
      modes = if settings(content)["show_phone"], do: [:online, :phone], else: [:online]

      Enum.uniq(
        grouped ++ PublicSessions.branches_with_sessions(org.id, branch_ids, offers, modes)
      )
    else
      []
    end
  end
end
