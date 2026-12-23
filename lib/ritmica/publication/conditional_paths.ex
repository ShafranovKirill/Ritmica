defmodule Ritmica.Publication.ConditionalPaths do
  @moduledoc false

  alias Ritmica.Scheduling.PublicSessions

  alias Ritmica.Payments
  alias Ritmica.ClientLogin.ProviderGateway
  alias Ritmica.Publication.{ContactLinks, BookingOptions, LoginMethods}
  defdelegate error_message(reason), to: Ritmica.Publication.PathMessages
  defdelegate session_rows(org, branch, first, last, offers, now, phone), to: PublicSessions

  defdelegate defaults(), to: BookingOptions
  defdelegate valid?(settings), to: BookingOptions
  defdelegate settings(content), to: BookingOptions
  defdelegate kind(content), to: BookingOptions
  defdelegate group?(content), to: BookingOptions
  defdelegate individual?(content), to: BookingOptions
  defdelegate pass_mode(content), to: BookingOptions
  defdelegate group_offers(content, offers, branch), to: BookingOptions

  def policies(org, _content, offers) do
    ids =
      for offer <- offers,
          offer.price_minor > 0 or offer.service[:prepayment_required],
          uniq: true,
          do: offer.service.id

    Payments.public_policies(org, ids)
  end

  def release(org, content, offers) do
    scoped = match?([_], content["branch_ids"]) or content["theme"]["services"] != nil

    if scoped and BookingOptions.kind(content) == "individual" and
         not Enum.any?(offers, &(&1.service[:service_type] != "group")) do
      {:error, :booking_catalog_empty}
    else
      release_options(org, content, offers)
    end
  end

  defp release_options(org, %{"form_type" => "custom", "conditional" => %{}} = content, offers) do
    methods = LoginMethods.available_login_methods(org.id, content)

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
          not ProviderGateway.configured?(org.id, "email") ->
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

  defp release_options(_, _, _), do: :ok

  defp phone_contact?(theme) do
    value = theme["contacts"]

    not is_nil(ContactLinks.phone_href(theme["phone"])) or
      (is_binary(value) and String.trim(value) != "")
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
