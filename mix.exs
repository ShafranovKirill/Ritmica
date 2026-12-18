defmodule Ritmica.MixProject do
  use Mix.Project

  def project do
    [
      app: :ritmica,
      version: "0.1.0",
      elixir: "~> 1.19.0",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      test_paths: ["test"],
      test_pattern: "*_test.exs",
      deps: deps()
    ]
  end

  def application do
    [
      mod: {Ritmica.Application, []},
      extra_applications: [:logger, :crypto, :inets, :ssl, :public_key]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:phoenix, "~> 1.8.0"},
      {:gettext, "~> 1.0"},
      {:phoenix_live_view, "~> 1.1.0"},
      {:phoenix_html, "~> 4.0"},
      {:salad_ui, "~> 0.14.9"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:bandit, "~> 1.11"},
      {:jason, "~> 1.4"},
      {:ecto_sql, "~> 3.14"},
      {:postgrex, ">= 0.22.0 and < 1.0.0"},
      {:oban, "~> 2.23"},
      {:ex_aws, "~> 2.6"},
      {:ex_aws_s3, "~> 2.6"},
      {:image, "~> 1.3.0"},
      {:tzdata, "~> 1.1"},
      {:elixlsx, "~> 0.6.0"},
      {:xlsx_reader, "~> 0.8.12"}
    ]
  end
end
