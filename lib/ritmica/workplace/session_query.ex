defmodule Ritmica.Workplace.SessionQuery do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Workplace.Session

  def active(digest, purpose) do
    now = DateTime.utc_now()

    query =
      from(s in Session,
        where:
          s.digest == ^digest and s.purpose == ^purpose and
            is_nil(s.revoked_at) and s.expires_at > ^now
      )

    Ritmica.Repo.one(query)
  end
end
