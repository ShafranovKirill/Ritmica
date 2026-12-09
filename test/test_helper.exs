# Keep capacity in the ten-connection sandbox pool for work beyond test owners.
ExUnit.start(max_cases: 8)
Ecto.Adapters.SQL.Sandbox.mode(Ritmica.Repo, :manual)
