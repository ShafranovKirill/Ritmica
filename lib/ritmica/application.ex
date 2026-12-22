defmodule Ritmica.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    :ok = configure_vips()
    :ok = Ritmica.Measurements.attach()

    endpoint = RitmicaWeb.Runtime.endpoint()

    children =
      [
        TwMerge.Cache,
        Ritmica.Repo
      ] ++
        Ritmica.Publication.Runtime.children() ++
        [
          {Phoenix.PubSub, name: Ritmica.PubSub},
          {Oban, Application.fetch_env!(:ritmica, Oban)},
          RitmicaWeb.Runtime.journal_relay(),
          endpoint
        ]

    Supervisor.start_link(children, strategy: :one_for_one, name: Ritmica.Supervisor)
  end

  defp configure_vips do
    :ok = Vix.Vips.block_untrusted_set(true)
    :ok = Vix.Vips.concurrency_set(1)
    :ok = Vix.Vips.cache_set_max(0)
    :ok = Vix.Vips.cache_set_max_mem(128 * 1024 * 1024)
    Vix.Vips.cache_set_max_files(0)
  end

  @impl true
  def config_change(changed, _new, removed) do
    RitmicaWeb.Runtime.config_change(changed, removed)
  end
end
