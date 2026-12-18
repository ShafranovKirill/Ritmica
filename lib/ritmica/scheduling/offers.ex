defmodule Ritmica.Scheduling.Offers do
  @moduledoc false
  defdelegate for_service(branch, service, performer, scope, lock? \\ false),
    to: Ritmica.Catalog,
    as: :schedule_offers
end
