defmodule Ritmica.Mail.Guard do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Mail.Sources.{Attempt, Challenge, Invitation, EmailCredential}

  def current?(id) do
    now = DateTime.utc_now()

    Repo.exists?(
      from(a in Attempt,
        where: a.id == ^id and a.status == "pending" and a.deliverable and a.expires_at > ^now
      )
    )
  end

  @doc false
  def invitation_current?(id) do
    now = DateTime.utc_now()

    Repo.exists?(
      from(i in Invitation,
        where:
          i.id == ^id and is_nil(i.revoked_at) and is_nil(i.accepted_at) and i.expires_at > ^now
      )
    )
  end

  def challenge_current?(id) do
    now = DateTime.utc_now()

    Repo.exists?(
      from(c in Challenge, where: c.id == ^id and is_nil(c.used_at) and c.expires_at > ^now)
    )
  end

  @doc false
  def client_invitation_current?(%{"invitation_id" => id, "email_version" => version}) do
    Repo.exists?(
      from(i in Invitation,
        join: e in EmailCredential,
        on: i.account_id == e.account_id,
        where:
          i.id == ^id and is_nil(i.revoked_at) and is_nil(i.accepted_at) and
            i.expires_at > ^DateTime.utc_now() and e.version == ^version and is_nil(e.revoked_at)
      )
    )
  end

  def client_invitation_current?(_), do: false
end
