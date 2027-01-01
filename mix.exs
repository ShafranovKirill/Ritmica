defmodule Ritmica.MixProject do
  use Mix.Project

  def project do
    [
      app: :ritmica,
      version: "0.1.0",
      elixir: "~> 1.19.5",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      test_paths: ["test"],
      test_pattern: "*_test.exs",
      relations: directories() ++ relations(Mix.env()),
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

  defp directories do
    for {name, owner, registry, provider} <- [
          {:access, "Access", Ritmica.Access.RelationDirectory, Ritmica.Access.Relations},
          {:identity, "Identity", Ritmica.Identity.RelationDirectory, Ritmica.Identity.Relations},
          {:setup, "Setup", Ritmica.Setup.RelationDirectory, Ritmica.Setup.Relations},
          {:organizations, "Organizations", Ritmica.Organizations.RelationDirectory,
           Ritmica.Organizations.Relations},
          {:customers, "Customers", Ritmica.Customers.RelationDirectory,
           Ritmica.Customers.Relations},
          {:publication, "Publication", Ritmica.Publication.RelationDirectory,
           Ritmica.Publication.Relations},
          {:public, "Public", Ritmica.Public.RelationDirectory, Ritmica.Public.Relations},
          {:visit_data, "VisitData", Ritmica.VisitData.RelationDirectory,
           Ritmica.VisitData.Relations},
          {:campaigns, "Growth", Ritmica.Campaigns.RelationDirectory,
           Ritmica.Campaigns.Relations},
          {:delivery, "Delivery", Ritmica.Delivery.RelationDirectory, Ritmica.Delivery.Relations},
          {:reports, "Reports", Ritmica.Reports.RelationDirectory, Ritmica.Reports.Relations},
          {:operations, "Operations", Ritmica.Operations.RelationDirectory,
           Ritmica.Operations.Relations},
          {:audit, "Access", Ritmica.Audit.RelationDirectory, Ritmica.Audit.Relations},
          {:network, "Visits", Ritmica.Network.RelationDirectory, Ritmica.Network.Relations},
          {:money, "Money", Ritmica.Money.RelationDirectory, Ritmica.Money.Relations},
          {:visits, "Visits", Ritmica.Visits.RelationDirectory, Ritmica.Visits.Relations},
          {:catalog, "Catalog", Ritmica.Catalog.RelationDirectory, Ritmica.Catalog.Relations},
          {:spaces, "Organizations", Ritmica.Spaces.RelationDirectory, Ritmica.Spaces.Relations},
          {:crm, "Growth", Ritmica.CRM.RelationDirectory, Ritmica.CRM.Relations}
        ] do
      {name,
       [
         registry: registry,
         modules: fn ->
           for line <- File.stream!("scripts/boundaries/modules.txt"),
               [^owner, mod | _] <- [String.split(line)],
               module = Module.concat([mod]),
               module not in [
                 Ritmica.Spaces.Relations,
                 Ritmica.Organizations.Relations,
                 Ritmica.Access.Relations,
                 Ritmica.Audit.Relations,
                 Ritmica.CRM.Relations,
                 Ritmica.Campaigns.Relations,
                 Ritmica.Visits.Relations,
                 Ritmica.Network.Relations
               ] or
                 module == provider,
               do: module
         end,
         allowed: fn mod, fun, arity ->
           mod == provider and arity == 2 and
             (fun == :read or
                (name in [
                   :audit,
                   :campaigns,
                   :catalog,
                   :access,
                   :identity,
                   :setup,
                   :money,
                   :visit_data,
                   :visits
                 ] and
                   fun == :load_set))
         end,
         markdown: "docs/modules/relations/#{name}.md",
         manifest: "docs/modules/relations/#{name}.json"
       ]}
    end
  end

  defp relations(:test) do
    for {name, registry, provider} <- [
          {:sample, Ritmica.RelixFixture.Directory, Ritmica.RelixFixture.People},
          {:links, Ritmica.RelixFixture.Index, Ritmica.RelixFixture.Links}
        ] do
      {name,
       [
         registry: registry,
         modules: [provider],
         allowed: fn mod, fun, arity ->
           mod == provider and fun in [:read, :load_set] and arity == 2
         end,
         markdown: "_build/test/#{name}.md",
         manifest: "_build/test/#{name}.json"
       ]}
    end
  end

  defp relations(_), do: []

  defp deps do
    [
      {:relix_relations, github: "ShafranovKirill/relix", tag: "v0.1.0"},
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
