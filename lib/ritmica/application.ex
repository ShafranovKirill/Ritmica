defmodule Ritmica.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    :ok = Ritmica.Media.Processor.configure()

    children = [
      TwMerge.Cache,
      Ritmica.Repo,
      Ritmica.Publication.PublicCache,
      Ritmica.Publication.EditorPreview,
      {Phoenix.PubSub, name: Ritmica.PubSub},
      {Oban, Application.fetch_env!(:ritmica, Oban)},
      RitmicaWeb.Endpoint
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: Ritmica.Supervisor)
  end

  @impl true
  def config_change(changed, _new, removed) do
    RitmicaWeb.Endpoint.config_change(changed, removed)
  end
end
