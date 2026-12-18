defmodule Ritmica.BaseURL do
  @moduledoc false
  def get, do: Application.fetch_env!(:ritmica, :base_url).()
end
