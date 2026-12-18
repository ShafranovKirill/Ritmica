defmodule Ritmica.Scheduling.BookingCreation do
  @moduledoc "Booking admission, idempotency, resource locks and funding in one transaction."
  import Ritmica.Scheduling.BookingAllocation,
    only: [create_all: 7, normalize_requests: 2]

  import Ritmica.Scheduling.BookingScope,
    only: [admission: 2, identity: 1, lock_resources: 3, replay: 3]

  alias Ritmica.{
    Access,
    Audit,
    Customers,
    OrganizationStorage,
    Payments
  }

  alias Ritmica.Command

  alias Ritmica.Scheduling.{
    SeriesPlan,
    Scope
  }

  def book(actor, org, key, customer_id, requests) do
    Access.run_locked(actor, org, :book, "FOR SHARE", fn member ->
      book_as(member, org, key, customer_id, requests)
    end)
  end

  def book_with_pass(actor, org, key, customer_id, requests, pass_id) when is_integer(pass_id) do
    Access.run_locked(actor, org, :book, "FOR SHARE", fn member ->
      book_as(member, org, key, customer_id, requests, {:pass, pass_id})
    end)
  end

  def book_for_customer_with_pass(
        {:customer, actor} = scope,
        org,
        key,
        customer_id,
        requests,
        pass_id
      )
      when is_integer(actor) and is_integer(org) and is_integer(pass_id) do
    OrganizationStorage.run(org, fn ->
      book_as(scope, org, key, customer_id, requests, {:pass, pass_id})
    end)
  end

  def book_weekly(actor, org, key, customer_id, %{branch_id: branch_id} = request, recurrence)
      when is_map(recurrence) do
    Access.run_locked(actor, org, :book, "FOR SHARE", fn member ->
      payload = {identity(member), customer_id, request, recurrence}

      Command.run(
        org,
        "book_weekly",
        key,
        payload,
        fn ->
          with {:ok, branch} <- Scope.branch(member, org, branch_id),
               {:ok, starts} <- weekly_starts(branch, recurrence),
               {:ok, requests} <-
                 normalize_requests(Enum.map(starts, &Map.put(request, :starts_at, &1)), member) do
            execute_book(member, org, customer_id, requests)
          end
        end,
        &replay(member, org, &1)
      )
    end)
  end

  def book_for_customer({:customer, account_id} = scope, org, key, customer_id, requests)
      when is_integer(account_id) and is_integer(org) do
    OrganizationStorage.run(org, fn ->
      book_as(scope, org, key, customer_id, requests, :public_checkout)
    end)
  end

  def public_book(slug, key, contact, requests) when is_map(contact) do
    with {:ok, org} <- Scope.public_organization(slug) do
      OrganizationStorage.run(org.id, fn ->
        book_as(
          :guest,
          org.id,
          key,
          Map.take(contact, [:name, :phone]),
          requests,
          :public_checkout
        )
      end)
    end
  end

  @doc false
  def book_published_guest(org, key, contact, requests)
      when is_integer(org) and is_map(contact) do
    OrganizationStorage.run(org, fn ->
      book_as(:guest, org, key, contact, requests, :public_checkout)
    end)
  end

  @doc false
  def public_for_account(account_id, org, key, contact, requests, pass_id \\ nil)
      when is_integer(account_id) and is_map(contact) and (is_nil(pass_id) or is_integer(pass_id)) do
    funding = if pass_id, do: {:pass, pass_id}, else: :public_checkout

    OrganizationStorage.run(org, fn ->
      book_as({:customer, account_id}, org, key, {:contact, contact}, requests, funding)
    end)
  end

  defp book_as(scope, org, key, customer_ref, requests, funding \\ :none) do
    with {:ok, requests} <- normalize_requests(requests, scope) do
      payload_customer = without_contact_flow(customer_ref)

      payload =
        if match?({:pass, _}, funding),
          do: {identity(scope), payload_customer, requests, funding},
          else: {identity(scope), payload_customer, requests}

      Command.run(
        org,
        "book",
        key,
        payload,
        fn ->
          {kind, actor} = identity(scope)

          Audit.with_source(kind, actor, fn ->
            execute_book(scope, org, customer_ref, requests, funding)
          end)
        end,
        &replay(scope, org, &1)
      )
      |> case do
        {:ok, ids} when funding == :public_checkout -> Payments.public_result(org, ids)
        result -> result
      end
    end
  end

  defp execute_book(scope, org, customer_ref, requests, funding \\ :none) do
    booking_form = contact_form(customer_ref)
    classic = classic_form?(customer_ref)

    with :ok <- if(booking_form, do: Scope.allow_public(org), else: admission(scope, org)),
         {:ok, context} <- lock_resources(scope, org, requests),
         {:ok, customer} <-
           resolve_customer(scope, org, customer_ref, context.branches[hd(requests).branch_id]),
         {:ok, local} <- Customers.local_link(customer, hd(requests).branch_id),
         :ok <-
           Ritmica.EmailContacts.attach_draft(
             %{local | account_id: customer.account_id},
             contact_flow_id(customer_ref)
           ),
         :ok <-
           Customers.store_public_consents(
             %{local | account_id: customer.account_id},
             contact_consents(customer_ref)
           ) do
      tracking =
        case customer_ref do
          {:contact, attrs} -> Map.get(attrs, :attribution)
          %{} = attrs -> Map.get(attrs, :attribution)
          _ -> nil
        end

      create_all(
        scope,
        local.id,
        requests,
        Map.merge(context, %{
          attribution: tracking,
          booking_form: booking_form,
          booking_journey: contact_journey(customer_ref),
          classic: classic,
          conditional_path: conditional_path?(customer_ref)
        }),
        nil,
        [],
        funding
      )
    end
  end

  defp without_contact_flow({:contact, attrs}), do: {:contact, without_contact_flow(attrs)}

  defp without_contact_flow(%{} = attrs) do
    payload =
      Map.drop(attrs, [
        :email_contact_flow_id,
        :booking_journey,
        :booking_form,
        :legacy_form,
        :classic,
        :conditional_path
      ])

    case attrs do
      %{booking_form: %{form_id: id}, legacy_form: false} -> Map.put(payload, :form_id, id)
      _ -> payload
    end
  end

  defp without_contact_flow(other), do: other

  defp conditional_path?({:contact, attrs}), do: conditional_path?(attrs)
  defp conditional_path?(%{conditional_path: true}), do: true
  defp conditional_path?(_), do: false

  defp classic_form?({:contact, attrs}), do: classic_form?(attrs)
  defp classic_form?(%{classic: true}), do: true
  defp classic_form?(_), do: false

  defp contact_form({:contact, attrs}), do: contact_form(attrs)
  defp contact_form(%{} = attrs), do: attrs[:booking_form]
  defp contact_form(_), do: nil

  defp contact_journey({:contact, attrs}), do: contact_journey(attrs)
  defp contact_journey(%{} = attrs), do: Map.get(attrs, :booking_journey)
  defp contact_journey(_), do: nil

  defp contact_flow_id({:contact, attrs}), do: contact_flow_id(attrs)
  defp contact_flow_id(%{} = attrs), do: Map.get(attrs, :email_contact_flow_id)
  defp contact_flow_id(_), do: nil

  defp contact_consents({:contact, attrs}), do: Map.get(attrs, :consents, [])
  defp contact_consents(%{} = attrs), do: Map.get(attrs, :consents, [])
  defp contact_consents(_), do: []

  defp resolve_customer(%Ritmica.Access{} = member, _, id, _),
    do: Customers.scoped_customer(member, id)

  defp resolve_customer({:customer, account}, org, {:contact, attrs}, branch),
    do: Customers.upsert_public_contact(account, org, branch.id, attrs)

  defp resolve_customer({:customer, _} = scope, org, id, _), do: Scope.customer(scope, org, id)

  defp resolve_customer(:guest, org, attrs, branch) do
    Customers.create_guest(org, branch.id, attrs)
  end

  defp weekly_starts(branch, %{first_day: day, time: time, count: count} = recurrence),
    do: SeriesPlan.weekly(branch, day, time, count, Map.get(recurrence, :every_weeks, 1))

  defp weekly_starts(_, _), do: {:error, :invalid_recurrence}
end
