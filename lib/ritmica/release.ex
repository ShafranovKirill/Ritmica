defmodule Ritmica.Release do
  @moduledoc false

  def migrate do
    Application.load(:ritmica)
    {:ok, _, _} = Ecto.Migrator.with_repo(Ritmica.Repo, &Ecto.Migrator.run(&1, :up, all: true))
  end
end
