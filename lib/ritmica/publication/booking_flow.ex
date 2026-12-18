defmodule Ritmica.Publication.BookingFlow do
  @moduledoc false
  alias Ritmica.Publication.{ConditionalPaths, IndividualScenario}

  def booking_type(%{"form_type" => "classic"}, [%{performer_id: id}], pass, required)
      when is_integer(id) and (is_nil(pass) or required),
      do: :ok

  def booking_type(%{"form_type" => "classic"}, _, _, _), do: {:error, :invalid_selection}

  def booking_type(%{"form_type" => "custom"} = content, requests, pass, required) do
    mode = ConditionalPaths.pass_mode(content)

    cond do
      mode == "required" and is_nil(pass) ->
        {:error, :pass_required}

      mode == "standard" and not required and not is_nil(pass) ->
        {:error, :invalid_selection}

      Enum.all?(requests, &Map.has_key?(&1, :session_id)) and ConditionalPaths.group?(content) ->
        :ok

      ConditionalPaths.individual?(content) ->
        case requests do
          [%{performer_id: person, offer_token: token}] when is_integer(person) ->
            if is_binary(token) or is_nil(content["target_key"]),
              do: :ok,
              else: {:error, :offer_changed}

          _ ->
            {:error, :invalid_selection}
        end

      true ->
        {:error, :invalid_selection}
    end
  end

  def booking_type(_, items, _, _) do
    if Enum.any?(items, &Map.has_key?(&1, :seats)), do: {:error, :invalid_selection}, else: :ok
  end

  @types %{"branch_id" => :branch, "service_id" => :service, "performer_id" => :performer}
  def keys, do: Map.keys(@types) ++ ["session_id"]

  def check(offers, %{"session_id" => _} = raw, %{} = session) do
    fields = %{
      "branch_id" => session.branch_id,
      "service_id" => session.service_id,
      "performer_id" => session.performer_id
    }

    if Map.merge(fields, Map.delete(raw, "session_id")) == fields,
      do: check(offers, fields, nil),
      else: {:error, :invalid_preselection}
  end

  def check(_, %{"session_id" => _}, nil), do: {:error, :invalid_preselection}

  def check(offers, fields, nil) do
    if fields == %{} or
         Enum.any?(offers, fn offer ->
           Enum.all?(fields, fn {key, id} -> offer[Map.fetch!(@types, key)].id == id end)
         end), do: :ok, else: {:error, :invalid_preselection}
  end

  def catalog(catalog, content) do
    catalog = limit_catalog(catalog, content)

    if content["form_type"] == "classic" do
      %{
        catalog
        | offerings: Enum.reject(catalog.offerings, &(&1.service[:service_type] == "group"))
      }
    else
      catalog
    end
  end

  def limit_catalog(catalog, content) do
    %{
      catalog
      | offerings:
          Enum.filter(catalog.offerings, fn offer ->
            branch?(content, offer.branch.id) and IndividualScenario.allows?(content, offer)
          end)
    }
  end

  def branch?(%{"branch_ids" => [_ | _] = ids}, id), do: id in ids
  def branch?(_, _), do: true
end
