defmodule Ritmica.Publication.MediaPrune do
  @moduledoc false
  use Oban.Worker, queue: :default

  @impl true
  def perform(_job) do
    Ritmica.Publication.Media.prune()
    :ok
  end
end
