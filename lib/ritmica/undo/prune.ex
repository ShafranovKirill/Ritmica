defmodule Ritmica.Undo.Prune do
  @moduledoc false
  use Oban.Worker, queue: :default

  @impl true
  def perform(_job) do
    Ritmica.Undo.prune_expired()
    :ok
  end
end
