defmodule Ritmica.Publication.MediaPrune do
  @moduledoc false
  use Oban.Worker, queue: :default, max_attempts: 3

  @impl true
  def perform(_job), do: Ritmica.Publication.Media.prune()
end
