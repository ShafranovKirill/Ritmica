defmodule Ritmica.Mail.Recipient do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Mail.Sources.{Customer, Preference, EmailCredential}

  defp address(account) do
    Repo.one(
      from(e in EmailCredential,
        where: e.account_id == ^account and is_nil(e.revoked_at),
        select: %{address: e.address, version: e.version}
      )
    )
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
    |> tap(fn result ->
      ids = if result, do: [customer], else: []
      Ritmica.Delivery.Relations.rows(ids, :email_recipient, {:company, org}, :customer, & &1)
    end)
  end

  def resolve({%{choice: "local", address: address, version: version}, _}),
    do: %{address: address, version: version}

  def resolve({%{choice: "account", version: version}, account})
      when is_integer(account) do
    case address(account) do
      %{address: address, version: account_version} ->
        encoded =
          :crypto.hash(:sha256, [version, account_version])
          |> Base.encode16(case: :lower)

        %{address: address, version: encoded}

      _ ->
        nil
    end
  end

  def resolve(_), do: nil
end
