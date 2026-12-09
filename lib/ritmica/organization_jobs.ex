defmodule Ritmica.OrganizationJobs do
  @moduledoc false

  alias Ritmica.{OrganizationStorage, Repo}

  def transaction(nil, callback), do: Repo.transact(callback)
  def transaction(org, callback), do: OrganizationStorage.run(org, callback)

  def result({:ok, result}), do: result
  def result({:error, :organization_paused}), do: {:snooze, 60}
  def result({:error, _} = error), do: error

  def args(org, key, id) when is_integer(org), do: %{key => id, version: 1, organization_id: org}
  def args(nil, key, id), do: %{key => id}
end
