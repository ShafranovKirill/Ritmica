defmodule Ritmica.Release do
  @moduledoc false

  alias Ritmica.{OrganizationMigrator, OrganizationTransfer, Repo}

  def migrate do
    with_repo(fn repo ->
      Ecto.Migrator.run(repo, :up, all: true)

      case OrganizationMigrator.run() do
        {:ok, summary} -> summary
        {:error, reason} -> raise "studio migrations stopped: #{inspect(reason)}"
      end
    end)
  end

  def studio_migrations, do: with_repo(fn _ -> OrganizationMigrator.status() end)

  def transfer(action, arguments)
      when action in [
             :begin,
             :copy,
             :switch,
             :cancel,
             :pause_after_switch,
             :resume_after_reconciliation
           ] do
    with_repo(fn _ -> apply(OrganizationTransfer, action, arguments) end)
  end

  defp with_repo(fun) do
    Application.load(:ritmica)
    {:ok, result, _} = Ecto.Migrator.with_repo(Repo, fun)
    result
  end
end
