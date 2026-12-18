defmodule Ritmica.ClientLogin do
  @moduledoc "Short-lived browser flows and one-time provider attempts for the public booking form."

  alias Ritmica.ClientLogin.{Attempts, ProviderGateway, Session}

  def begin(slug, attrs) do
    Session.begin(slug, attrs, fn org, content ->
      with {:ok, catalog} <- Ritmica.Publication.published_catalog(org.slug, content),
           {:ok, raw} <- scope_selection(slug, Map.get(attrs, "selection", %{})),
           do: Ritmica.Publication.selection(org.id, catalog.offerings, raw)
    end)
  end

  defp scope_selection(ref, selection) when is_map(selection) do
    case Ritmica.Access.Forms.reference(ref) do
      {_, {:branch, _base, branch}, _} ->
        case Ecto.Type.cast(:id, Map.get(selection, "branch_id", branch)) do
          {:ok, ^branch} -> {:ok, Map.put(selection, "branch_id", branch)}
          _ -> {:error, :invalid_preselection}
        end

      _ ->
        {:ok, selection}
    end
  end

  defp scope_selection(_, _), do: {:error, :invalid_preselection}

  defdelegate status(slug, token), to: Session
  defdelegate with_version(slug, token, fun), to: Session
  defdelegate with_flow(slug, token, callback, mode \\ :active), to: Session
  defdelegate start(slug, token, provider, attrs), to: Attempts
  defdelegate verify(slug, token, provider, state, proof), to: Attempts
  defdelegate launch(ticket), to: Attempts
  defdelegate oauth_callback(provider, token, proof), to: Attempts
  defdelegate configured?(org, method), to: ProviderGateway
end
