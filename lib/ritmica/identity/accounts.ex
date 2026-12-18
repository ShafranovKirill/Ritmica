defmodule Ritmica.Identity.Accounts do
  @moduledoc false
  alias Ritmica.Identity.Account
  alias Ritmica.Repo
  def create_account(attrs), do: %Account{} |> Account.changeset(attrs) |> Repo.insert()

  def provision_operator(name) do
    %Account{operator: true}
    |> Account.changeset(%{name: name})
    |> Repo.insert()
  end
end
