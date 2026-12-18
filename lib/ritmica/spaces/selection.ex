defmodule Ritmica.Spaces.Selection do
  @moduledoc "Filter available choices by service before checking live occupancy."
  def compatible(spaces, service) do
    Enum.filter(spaces, fn s ->
      is_nil(s.archived_at) and
        (s.service_mode == :all or service in [nil, ""] or
           Enum.any?(s.service_ids, &(to_string(&1) == to_string(service))))
    end)
  end
end
