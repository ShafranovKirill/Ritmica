defmodule Ritmica.Publication.Draft do
  @moduledoc false
  import Ecto.Changeset
  alias Ritmica.{Audit, Repo}
  alias Ritmica.Publication.{ConditionalPaths, IndividualScenario, FormOrigin}
  @paths ~w(service_first performer_first time_first free_order preselected group_schedule)
  @blocks ~w(home services team contacts booking)
  @defaults %{
    "blocks" => %{"booking" => %{}},
    "theme" => %{},
    "locale" => "ru",
    "analytics_enabled" => false,
    "fields" => [%{"key" => "name", "required" => true}, %{"key" => "phone", "required" => true}],
    "consents" => [],
    "origins" => [],
    "paths" => @paths,
    "branding" => true,
    "contact_required" => false,
    "telegram" => false,
    "email_login" => false,
    "vk" => true,
    "call" => true,
    "sms" => true
  }

  def defaults, do: @defaults

  defp valid_guest_page?(%{"guest_only" => true} = content) do
    content["form_type"] == "classic" and match?([_], content["branch_ids"]) and
      content["fields"] == @defaults["fields"] ++ [%{"key" => "comment", "required" => false}] and
      Enum.all?(~w(contact_required vk call sms telegram email_login), &(content[&1] == false))
  end

  defp valid_guest_page?(content), do: not Map.has_key?(content, "guest_only")

  def persist(actor, page, content) do
    org = page.organization_id

    if content == page.draft do
      {:ok, page}
    else
      next = if is_nil(page.draft), do: 1, else: page.revision + 1

      with :ok <- Ritmica.Publication.Media.touch_references(page.id, page.draft, content),
           {:ok, page} <-
             Repo.insert_or_update(
               change(page,
                 draft: content,
                 revision: next,
                 draft_by: actor,
                 draft_at: DateTime.utc_now(),
                 ready_revision: nil,
                 ready_by: nil,
                 ready_source: nil,
                 ready_reason: nil,
                 ready_at: nil
               )
             ),
           {:ok, _} <- Audit.record(actor, org, "publication.draft_saved", page.id) do
        {:ok, page}
      end
    end
  end

  def validate(%{"origins" => origins, "paths" => paths, "blocks" => blocks} = content)
      when is_list(origins) and is_list(paths) and is_map(blocks) do
    valid_origins =
      Enum.all?(
        origins,
        &(is_binary(&1) and FormOrigin.safe_url?(&1) and FormOrigin.origin_of(&1) == &1)
      )

    if Map.keys(content) --
         (Map.keys(@defaults) ++
            ~w(guest_only form_type branch_ids individual conditional metrica_enabled address_visible bilingual)) ==
         [] and
         valid_guest_page?(content) and
         Map.get(content, "address_visible", true) in [true, false] and
         Map.get(content, "bilingual", false) in [true, false] and
         content["locale"] in ~w(ru en) and content["metrica_enabled"] in [nil, true, false] and
         ConditionalPaths.valid?(content["conditional"]) and
         IndividualScenario.valid?(content["individual"]) and valid_origins and
         paths != [] and paths -- @paths == [] and Map.keys(blocks) -- @blocks == [] and
         Enum.all?(Map.values(blocks), &is_map/1) and is_map(content["theme"]) and
         is_list(content["fields"]) and Enum.all?(content["fields"], &is_map/1) and
         is_list(content["consents"]) and valid_consents?(content["consents"]) and
         Enum.all?(
           ~w(branding contact_required telegram email_login vk call sms analytics_enabled),
           &is_boolean(content[&1])
         ) do
      case Jason.encode(content) do
        {:ok, json} when byte_size(json) <= 32_768 -> {:ok, Jason.decode!(json)}
        _ -> {:error, :invalid_publication}
      end
    else
      {:error, :invalid_publication}
    end
  end

  def validate(_), do: {:error, :invalid_publication}

  def normalize_origins(%{"origins" => origins} = content) when is_list(origins),
    do:
      Map.put(
        content,
        "origins",
        origins |> Enum.map(&FormOrigin.normalize_origin/1) |> Enum.uniq()
      )

  def normalize_origins(content), do: content

  defp valid_consents?(definitions) do
    Enum.all?(definitions, fn
      %{"purpose" => purpose, "version" => version, "required" => required} ->
        is_binary(purpose) and byte_size(purpose) in 1..80 and is_binary(version) and
          byte_size(version) in 1..80 and is_boolean(required) and
          (purpose not in ~w(analytics marketing) or not required)

      _ ->
        false
    end) and
      length(definitions) == length(Enum.uniq_by(definitions, & &1["purpose"]))
  end
end
