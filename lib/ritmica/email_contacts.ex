defmodule Ritmica.EmailContacts.Draft do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:flow_id, :id, autogenerate: false}
  schema "email_contact_drafts" do
    field(:organization_id, :id)
    field(:account_id, :id)
    field(:customer_id, :id)
    field(:choice, :string)
    field(:address, :string, redact: true)
    field(:version, Ecto.UUID)
  end
end

defmodule Ritmica.EmailContacts.Preference do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:customer_id, :id, autogenerate: false}
  schema "customer_email_contacts" do
    field(:organization_id, :id)
    field(:choice, :string)
    field(:address, :string, redact: true)
    field(:version, Ecto.UUID)
    field(:consent_version, :string)
    field(:enabled_at, :utc_datetime_usec)
    field(:revoked_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec)
  end
end

defmodule Ritmica.EmailContacts do
  @moduledoc "Client-selected service email preferences scoped to a booking customer."

  import Ecto.Query

  alias Ritmica.{Access, ClientLogin, Customers, EmailAudit, EmailChallenges, EmailIdentity, Repo}
  alias Ritmica.Customers.Customer
  alias Ritmica.Identity.Account
  alias __MODULE__.{Draft, Preference}

  @purpose "service_contact"
  @consent_version "service-email-v1"

  def status(slug, token) do
    with_email_flow(slug, token, fn flow ->
      preference =
        case customer(flow) do
          %Customer{id: id} -> Repo.get(Preference, id)
          nil -> Repo.get(Draft, flow.id)
        end

      current = resolve({preference, flow.account_id})

      {:ok,
       %{
         enabled: not is_nil(current),
         source: preference && preference.choice,
         email: if(current, do: Ritmica.Mail.mask(current.address))
       }}
    end)
  end

  def request(slug, token, %{"email" => address, "consent" => true}, ip) do
    with_email_flow(slug, token, fn flow ->
      EmailChallenges.issue(scope(flow), @purpose, address, ip, true)
    end)
    |> EmailChallenges.audit_rate_limit(slug, token, @purpose)
  end

  def request(_, _, _, _), do: {:error, :consent_required}

  def confirm(slug, token, %{"id" => id, "code" => code}),
    do: confirm(slug, token, %{"attempt_id" => id, "code" => code})

  def confirm(slug, token, %{"attempt_id" => id, "code" => code}) do
    with_email_flow(slug, token, fn flow ->
      EmailChallenges.verify(scope(flow), @purpose, id, code, fn proof ->
        choose(flow, "local", proof.original_address)
      end)
    end)
    |> unwrap()
  end

  def confirm(_, _, _), do: {:error, :invalid_code}

  def use_account(slug, token, %{"consent" => true}) do
    with_email_flow(slug, token, fn flow ->
      with account when is_integer(account) <- flow.account_id,
           %{} <- EmailIdentity.address(account) do
        EmailChallenges.cancel(scope(flow), @purpose)
        choose(flow, "account", nil)
      else
        _ -> {:error, :email_unavailable}
      end
    end)
  end

  def use_account(_, _, _), do: {:error, :consent_required}

  def disable(slug, token) do
    with_email_flow(slug, token, fn flow ->
      EmailChallenges.cancel(scope(flow), @purpose)
      choose(flow, "disabled", nil)
    end)
  end

  defp choose(flow, choice, address) do
    draft = %Draft{
      flow_id: flow.id,
      organization_id: flow.organization_id,
      account_id: flow.account_id,
      choice: choice,
      address: address,
      version: Ecto.UUID.generate()
    }

    with :ok <- apply_choice(draft, customer(flow)),
         {:ok, _} <-
           EmailAudit.record(
             flow.account_id,
             flow.organization_id,
             draft.version,
             "service_contact",
             choice
           ) do
      {:ok, %{verified: choice != "disabled"}}
    end
  end

  defp customer(%{account_id: account, organization_id: org}) when is_integer(account) do
    Repo.one(
      from(c in Customer,
        where: c.organization_id == ^org and c.account_id == ^account,
        lock: "FOR NO KEY UPDATE"
      )
    )
  end

  defp customer(%{id: flow_id, organization_id: org}) do
    Repo.one(
      from(d in Draft,
        join: c in Customer,
        on: d.customer_id == c.id and d.organization_id == c.organization_id,
        where: d.flow_id == ^flow_id and d.organization_id == ^org and is_nil(c.account_id),
        select: c,
        lock: "FOR NO KEY UPDATE"
      )
    )
  end

  defp apply_choice(draft, nil) do
    case Repo.insert(draft,
           on_conflict: {:replace, [:account_id, :customer_id, :choice, :address, :version]},
           conflict_target: :flow_id
         ) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp apply_choice(draft, customer) do
    with :ok <- save_preference(draft, customer) do
      if is_nil(customer.account_id) do
        apply_choice(%{draft | customer_id: customer.id}, nil)
      else
        Repo.delete_all(from(d in Draft, where: d.flow_id == ^draft.flow_id))
        :ok
      end
    end
  end

  def attach_draft(_customer, nil), do: :ok

  def attach_draft(customer, flow_id) do
    case Repo.get(Draft, flow_id) do
      %Draft{organization_id: org, account_id: account, customer_id: nil} = draft
      when org == customer.organization_id and account == customer.account_id ->
        apply_choice(draft, customer)

      _ ->
        :ok
    end
  end

  defp save_preference(draft, customer) do
    now = DateTime.utc_now()

    preference = %Preference{
      customer_id: customer.id,
      organization_id: customer.organization_id,
      choice: draft.choice,
      address: draft.address,
      version: draft.version,
      consent_version: @consent_version,
      enabled_at: if(draft.choice != "disabled", do: now),
      revoked_at: if(draft.choice == "disabled", do: now)
    }

    case Repo.insert(preference,
           on_conflict:
             {:replace,
              [
                :choice,
                :address,
                :version,
                :consent_version,
                :enabled_at,
                :revoked_at,
                :updated_at
              ]},
           conflict_target: :customer_id
         ) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  def staff_status(actor, org, id) do
    Access.run(actor, org, :customers, fn member ->
      with true <- Access.contacts?(member),
           {:ok, _} <- Customers.scoped_customer(member, id) do
        contact = for_booking(%{customer_id: id, organization_id: org})
        {:ok, contact && %{address: contact.address, verified: true}}
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  def for_booking(%{customer_id: customer, organization_id: org}) do
    from(p in Preference,
      join: c in Customer,
      on: c.id == p.customer_id and c.organization_id == p.organization_id,
      join: root in Customer,
      on: root.id == c.person_id and root.organization_id == c.organization_id,
      where: p.customer_id == ^customer and p.organization_id == ^org,
      select: {p, root.account_id}
    )
    |> Repo.one()
    |> resolve()
  end

  defp resolve({%{choice: "local", address: address, version: version}, _}),
    do: %{address: address, version: version}

  defp resolve({%{choice: "account", version: version}, account})
       when is_integer(account) do
    case EmailIdentity.address(account) do
      %{address: address, version: account_version} ->
        encoded =
          :crypto.hash(:sha256, [version, account_version])
          |> Base.encode16(case: :lower)

        %{address: address, version: encoded}

      _ ->
        nil
    end
  end

  defp resolve(_), do: nil

  defp with_email_flow(slug, token, callback) do
    ClientLogin.with_flow(slug, token, fn flow, _, _ ->
      with :ok <- lock_current_account(flow), do: callback.(flow)
    end)
  end

  defp lock_current_account(%{account_id: nil}), do: :ok

  defp lock_current_account(%{account_id: account, session_version: version}) do
    case Repo.one(from(a in Account, where: a.id == ^account, lock: "FOR NO KEY UPDATE")) do
      %Account{client_session_version: ^version} -> :ok
      _ -> {:error, :not_found}
    end
  end

  defp unwrap({:ok, {:rejected, reason}}), do: {:error, reason}
  defp unwrap(result), do: result

  defp scope(flow),
    do: %{flow_id: flow.id, organization_id: flow.organization_id, account_id: flow.account_id}
end
