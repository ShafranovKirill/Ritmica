defmodule Ritmica.ShiftCancellations.Closing do
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Payments.ShiftItem

  def session_closing?(id), do: Repo.exists?(from(i in ShiftItem, where: i.session_id == ^id))
end
