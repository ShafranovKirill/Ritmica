defmodule Ritmica.Search do
  @moduledoc """
  Ecto predicates for authorized queries. Callers choose the searchable columns
  and bind the user input as a query parameter.
  """

  # Treat %, _ and backslashes as literal characters in names and addresses.
  defmacro contains_ci(field, term) do
    quote do
      fragment("strpos(lower(?), lower(?)) > 0", unquote(field), unquote(term))
    end
  end

  # Only pass digit patterns prepared by the relevant phone policy.
  defmacro phone_matches(field, patterns) do
    quote do
      fragment(
        "regexp_replace(?, '[^0-9]', '', 'g') LIKE ANY(?)",
        unquote(field),
        type(unquote(patterns), {:array, :string})
      )
    end
  end
end
