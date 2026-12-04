defmodule Ritmica.PublicBooking do
  @moduledoc "Published-form commands using the same booking engine as the staff journal."

  alias Ritmica.{
    Access,
    Analytics,
    Bookings,
    Catalog,
    ClientLogin,
    EmailContacts,
    Publication,
    Repo,
    Scheduling,
    Waitlist
  }

  alias Ritmica.Customers.Customer
  alias Ritmica.Scheduling.{Booking, Journal}

  def form(slug, mode, origin, preselection, invitation) do
    case invitation do
      nil ->
        Publication.form(slug, mode, origin, preselection)

      token ->
        Publication.with_form(slug, fn org, _, _ ->
          with {:ok, slot} <- Waitlist.resolve(org.id, token),
               filters = Map.delete(slot, "starts_at"),
               {:ok, form} <- Publication.form(slug, mode, origin, filters),
               {:ok, branch} <-
                 Access.found(
                   Repo.get_by(Ritmica.Organizations.Branch,
                     id: slot["branch_id"],
                     organization_id: org.id
                   )
                 ),
               day = Ritmica.Scheduling.Calendar.local_date(slot["starts_at"], branch),
               {:ok, availability} <-
                 Scheduling.public_availability(
                   org.slug,
                   branch.id,
                   slot["service_id"],
                   day,
                   slot["performer_id"]
                 ) do
            available =
              Enum.any?(
                availability.slots,
                &(DateTime.compare(&1.starts_at, slot["starts_at"]) == :eq)
              )

            {:ok, Map.put(form, :invitation, Map.put(slot, "available", available))}
          end
        end)
    end
  end

  def availability(slug, %{"date" => date} = filters) when is_binary(date) do
    Publication.with_form(slug, fn org, _, _ ->
      with {:ok, id} <- id(filters["branch_id"]),
           {:ok, service} <- id(filters["service_id"]),
           {:ok, performer} <- performer(filters["performer_id"]),
           {:ok, date} <- Date.from_iso8601(date) do
        Scheduling.public_availability(org.slug, id, service, date, performer)
      else
        _ -> {:error, :invalid_selection}
      end
    end)
  end

  def availability(_, _), do: {:error, :invalid_selection}

  def book(slug, token, key, attrs) when is_map(attrs) do
    with {:ok, requests} <- requests(attrs["requests"]),
         {:ok, pass_id} <- optional_id(attrs["pass_id"]) do
      with_context(slug, token, fn flow, org, content ->
        with :ok <- required_fields(content, requests, slug, token),
             {:ok, contact} <- contact(flow, content, attrs),
             tracking = Analytics.public_context(content, attrs, flow && flow.attribution),
             answers = Map.get(attrs, "consents", %{}),
             answers =
               if(tracking && is_map(answers),
                 do: Map.put_new(answers, "analytics", true),
                 else: answers
               ),
             {:ok, consents} <- consents(content, answers),
             contact = Map.put(contact, :consents, consents),
             contact = Map.put(contact, :email_contact_flow_id, flow && flow.id),
             contact = if(tracking, do: Map.put(contact, :attribution, tracking), else: contact),
             {:ok, ids} <-
               book_contact(
                 flow,
                 org,
                 key,
                 contact,
                 requests,
                 pass_id
               ) do
          {:ok, ids}
        end
      end)
    end
  end

  def history(slug, token) do
    own(
      slug,
      token,
      fn scope, org, customer ->
        Journal.own_history(scope, org, customer.id)
      end,
      allow_empty: true
    )
  end

  def cancel(slug, token, key, booking, reason) do
    with {:ok, booking} <- id(booking) do
      own(slug, token, fn scope, org, _ ->
        Bookings.cancel_own(scope, org, key, booking, reason)
      end)
    end
  end

  def reschedule(slug, token, key, booking, attrs) do
    with {:ok, booking} <- id(booking),
         {:ok, request} <- request(attrs) do
      own(slug, token, fn scope, org, _ ->
        Bookings.reschedule_own(scope, org, key, booking, request)
      end)
    end
  end

  def repeat(slug, token, booking) do
    with {:ok, booking} <- id(booking) do
      own(slug, token, fn _, org, customer ->
        with {:ok, visit} <-
               Access.found(
                 Repo.get_by(Booking, organization_id: org, customer_id: customer.id, id: booking)
               ),
             {:ok, organization} <-
               Access.found(Repo.get(Ritmica.Organizations.Organization, org)),
             {:ok, catalog} <- Catalog.public_catalog(organization.slug) do
          Publication.selection(org, catalog.offerings, %{
            "branch_id" => visit.branch_id,
            "service_id" => visit.service_id
          })
        end
      end)
    end
  end

  defp own(slug, token, fun, opts \\ []) do
    ClientLogin.with_flow(slug, token, fn flow, org, content ->
      if flow.authentication_method == :email or authorized?(flow, content) do
        case Repo.get_by(Customer, organization_id: org.id, account_id: flow.account_id) do
          nil -> if opts[:allow_empty], do: {:ok, []}, else: {:error, :not_found}
          customer -> fun.({:customer, flow.account_id}, org.id, customer)
        end
      else
        {:error, :contact_required}
      end
    end)
  end

  defp with_context(slug, nil, fun) do
    Publication.with_form(slug, fn org, _, content -> fun.(nil, org, content) end)
  end

  defp with_context(slug, token, fun), do: ClientLogin.with_flow(slug, token, fun)

  defp required_fields(content, requests, slug, token) do
    required = for %{"key" => key, "required" => true} <- content["fields"], do: key

    with :ok <- required_comment(required, requests) do
      if "email" in required do
        case EmailContacts.status(slug, token) do
          {:ok, %{enabled: true}} -> :ok
          _ -> {:error, :email_required}
        end
      else
        :ok
      end
    end
  end

  defp required_comment(required, requests) do
    if "comment" in required and
         Enum.any?(requests, fn item ->
           not is_binary(item.comment) or not String.valid?(item.comment) or
             String.trim(item.comment) == ""
         end),
       do: {:error, :comment_required},
       else: :ok
  end

  defp contact(flow, content, attrs) do
    name = attrs["name"]

    cond do
      flow && authorized?(flow, content) && flow.contact_source == :verified ->
        {:ok, %{name: name, phone: flow.phone, source: :verified}}

      flow && authorized?(flow, content) ->
        {:ok, %{name: name, phone: attrs["phone"], source: :manual}}

      content["contact_required"] or (flow && flow.account_id) ->
        {:error, :contact_required}

      true ->
        {:ok, %{name: name, phone: attrs["phone"], source: :manual}}
    end
  end

  defp authorized?(%{account_id: account} = flow, content) when is_integer(account) do
    allowed = flow.social_provider != :telegram or content["telegram"]

    allowed and
      (flow.contact_source == :verified or flow.social_provider == :vk or
         not content["contact_required"])
  end

  defp authorized?(_, _), do: false

  defp book_contact(%{account_id: actor}, org, key, contact, requests, pass_id)
       when is_integer(actor) do
    Bookings.public_for_account(actor, org.id, key, contact, requests, pass_id)
  end

  defp book_contact(_, org, key, contact, requests, nil) do
    Bookings.book_published_guest(org.id, key, contact, requests)
  end

  defp book_contact(_, _, _, _, _, _), do: {:error, :contact_required}

  defp optional_id(nil), do: {:ok, nil}
  defp optional_id(value), do: id(value)

  defp consents(content, answers) when is_map(answers) do
    definitions = content["consents"]

    if Map.keys(answers) -- Enum.map(definitions, & &1["purpose"]) == [] and
         Enum.all?(definitions, fn definition ->
           case Map.fetch(answers, definition["purpose"]) do
             {:ok, true} -> true
             {:ok, false} -> not definition["required"]
             :error -> not definition["required"]
             _ -> false
           end
         end) do
      {:ok,
       for(
         definition <- definitions,
         Map.has_key?(answers, definition["purpose"]),
         do: %{
           purpose: definition["purpose"],
           policy_version: definition["version"],
           granted: answers[definition["purpose"]]
         }
       )}
    else
      {:error, :consent_required}
    end
  end

  defp consents(_, _), do: {:error, :consent_required}

  defp requests(items) when is_list(items) and length(items) in 1..100 do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      case request(item) do
        {:ok, selection} -> {:cont, {:ok, [selection | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, items} -> {:ok, Enum.reverse(items)}
      error -> error
    end
  end

  defp requests(_), do: {:error, :invalid_selection}

  defp request(%{"session_id" => session, "branch_id" => branch} = item) do
    with {:ok, session} <- id(session),
         {:ok, branch} <- id(branch),
         do: {:ok, %{session_id: session, branch_id: branch, comment: item["comment"]}}
  end

  defp request(%{"branch_id" => branch, "service_id" => service, "starts_at" => starts} = item)
       when is_binary(starts) do
    with {:ok, branch} <- id(branch),
         {:ok, service} <- id(service),
         {:ok, performer} <- performer(item["performer_id"]),
         {:ok, starts, _} <- DateTime.from_iso8601(starts) do
      {:ok,
       %{
         branch_id: branch,
         service_id: service,
         performer_id: performer,
         starts_at: starts,
         comment: item["comment"]
       }}
    else
      _ -> {:error, :invalid_selection}
    end
  end

  defp request(_), do: {:error, :invalid_selection}
  defp performer(value) when value in [nil, "any"], do: {:ok, :any}
  defp performer(value), do: id(value)

  defp id(value) do
    case Ecto.Type.cast(:id, value) do
      {:ok, id} when is_integer(id) and id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> {:error, :invalid_selection}
    end
  end
end
