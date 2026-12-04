defmodule Ritmica.Publication do
  @moduledoc "Versioned public form and template content. Staff commands use trusted account IDs."
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, Audit, Catalog, Organizations, Repo, SiteAddresses}
  alias Ritmica.Publication.PublishedForm

  @paths ~w(service_first performer_first time_first free_order preselected group_schedule)
  @blocks ~w(home services team contacts booking)
  @defaults %{
    "blocks" => %{"booking" => %{}},
    "theme" => %{},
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

  defmodule Page do
    use Ecto.Schema

    @primary_key {:organization_id, :id, autogenerate: false}
    schema "publications" do
      field(:draft, :map)
      field(:version_id, :id)
      field(:revision, :integer, default: 1)
      field(:ready_revision, :integer)
      field(:ready_by, :id)
      field(:ready_at, :utc_datetime_usec)
      field(:ready_source, :string)
      field(:ready_reason, :string, redact: true)
      field(:draft_by, :id)
      field(:draft_at, :utc_datetime_usec)
    end
  end

  defmodule Version do
    use Ecto.Schema

    schema "publication_versions" do
      field(:organization_id, :id)
      field(:content, :map)
      field(:draft_revision, :integer)
      field(:release_key, :string, redact: true)
      field(:release_actor_id, :id)
      field(:release_url, :string)
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end

  def defaults, do: @defaults

  def save_draft(actor, org, attrs), do: save_draft(actor, org, attrs, nil)

  def save_draft(actor, org, attrs, revision)
      when is_map(attrs) and (is_integer(revision) or is_nil(revision)) do
    manage(actor, org, fn organization ->
      page = Repo.get(Page, org) || %Page{organization_id: org}
      content = @defaults |> Map.merge(page.draft || %{}) |> Map.merge(attrs)

      with :ok <- online(organization),
           :ok <- expected(page, revision),
           {:ok, content} <- validate(content) do
        if content == page.draft do
          {:ok, result(organization, page)}
        else
          next = if is_nil(page.draft), do: 1, else: page.revision + 1

          with {:ok, page} <-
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
               {:ok, _} <- Audit.record(actor, org, "publication.draft_saved", org) do
            {:ok, result(organization, page)}
          end
        end
      end
    end)
  end

  def preview(actor, org) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           {:ok, page} <- Access.found(Repo.get(Page, org)) do
        {:ok, result(organization, page)}
      end
    end)
  end

  def preview_catalog(actor, org) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization), do: Catalog.preview_catalog(org)
    end)
  end

  def preview_version(actor, org, version_id) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           {:ok, version} <-
             Access.found(Repo.get_by(Version, id: version_id, organization_id: org)) do
        {:ok, version.content}
      end
    end)
  end

  def mark_ready(actor, org, revision, reason \\ nil) when is_integer(revision) do
    manage(actor, org, fn organization ->
      with :ok <- online(organization),
           {:ok, page} <- Access.found(Repo.get(Page, org)),
           :ok <- expected(page, revision),
           {:ok, source} <- ready_source(actor, org, reason),
           {:ok, page} <-
             Repo.update(
               change(page,
                 ready_revision: revision,
                 ready_by: actor,
                 ready_source: source,
                 ready_reason: reason,
                 ready_at: DateTime.utc_now()
               ),
               log: false
             ),
           {:ok, _} <- Audit.record(actor, org, "publication.ready", org) do
        {:ok, result(organization, page)}
      end
    end)
  end

  def versions(actor, org) do
    manage(actor, org, fn _ ->
      versions =
        Repo.all(
          from(v in Version,
            where: v.organization_id == ^org,
            order_by: [desc: v.id],
            select: %{id: v.id, inserted_at: v.inserted_at}
          )
        )

      current =
        case Repo.get(Page, org) do
          %Page{version_id: id} -> id
          nil -> nil
        end

      {:ok, %{current: current, versions: versions}}
    end)
  end

  def publish(actor, org) do
    with :ok <- Access.operator(actor),
         {:ok, %{revision: revision}} <- preview(actor, org) do
      publish(actor, org, revision, "revision:#{revision}")
    end
  end

  def publish(actor, org, revision, key)
      when is_integer(revision) and is_binary(key) and byte_size(key) in 1..120 do
    if String.valid?(key) and not String.contains?(key, <<0>>) do
      Access.run_operator(actor, fn ->
        with {:ok, organization} <- Organizations.lock(org),
             :ok <- online(organization),
             {:ok, page} <- Access.found(Repo.get(Page, org)) do
          case Repo.get_by(Version,
                 organization_id: org,
                 release_actor_id: actor,
                 release_key: key
               ) do
            %Version{draft_revision: ^revision} = version ->
              {:ok, %{version: version.id, url: version.release_url}}

            nil ->
              release(actor, organization, page, revision, key)

            _ ->
              {:error, :idempotency_conflict}
          end
        end
      end)
    else
      {:error, :invalid_idempotency_key}
    end
  end

  def publish(_, _, _, _), do: {:error, :invalid_input}

  defp release(actor, organization, page, revision, key) do
    org = organization.id

    with :ok <- expected(page, revision),
         true <- page.ready_revision == revision,
         {:ok, url} <- SiteAddresses.ready_url(org),
         {:ok, version} <-
           Repo.insert(%Version{
             organization_id: org,
             content: page.draft,
             draft_revision: revision,
             release_actor_id: actor,
             release_key: key,
             release_url: url
           }) do
      activate(actor, organization, page, version)
    else
      false -> {:error, :publication_not_ready}
      error -> error
    end
  end

  defp expected(%Page{draft: nil}, 0), do: :ok
  defp expected(_, nil), do: :ok
  defp expected(%Page{revision: revision}, revision), do: :ok
  defp expected(%Page{revision: revision}, _), do: {:error, {:stale, revision}}

  defp ready_source(actor, org, nil) do
    case Access.authorize(actor, org, :manage) do
      {:ok, _} -> {:ok, "owner"}
      _ -> {:error, :owner_approval_required}
    end
  end

  defp ready_source(actor, _, reason) when is_binary(reason) and byte_size(reason) in 1..2_000 do
    if Access.operator(actor) == :ok and String.valid?(reason) and
         not String.contains?(reason, <<0>>) and String.trim(reason) != "" do
      {:ok, "operator"}
    else
      {:error, :owner_approval_required}
    end
  end

  defp ready_source(_, _, _), do: {:error, :owner_approval_required}

  defp online(%{enabled_blocks: blocks}) do
    if :online_booking in blocks, do: :ok, else: {:error, :block_disabled}
  end

  defp result(organization, page) do
    address =
      case SiteAddresses.ready_url(organization.id) do
        {:ok, url} -> url
        _ -> nil
      end

    %{
      content: page.draft,
      revision: page.revision,
      ready_revision: page.ready_revision,
      ready_by: page.ready_by,
      ready_at: page.ready_at,
      ready_source: page.ready_source,
      url: address || permanent_url(organization.slug)
    }
  end

  def rollback(actor, org, version_id) when is_integer(version_id) do
    Access.run_operator(actor, fn ->
      with {:ok, organization} <- Organizations.lock(org),
           :ok <- online(organization),
           {:ok, _} <- SiteAddresses.ready_url(org),
           {:ok, page} <- Access.found(Repo.get(Page, org)),
           {:ok, version} <-
             Access.found(Repo.get_by(Version, id: version_id, organization_id: org)) do
        activate(actor, organization, page, version)
      end
    end)
  end

  def unpublish(actor, org), do: Organizations.set_catalog_public(actor, org, false)

  defdelegate current(org), to: PublishedForm
  defdelegate required?(org), to: PublishedForm
  defdelegate with_form(form, callback), to: PublishedForm
  defdelegate form(slug, mode, origin, preselection \\ %{}), to: PublishedForm
  defdelegate selection(org, offerings, raw), to: PublishedForm
  defdelegate allow_display(content, mode, origin), to: PublishedForm
  defdelegate return_to(slug, content, url), to: PublishedForm
  defdelegate permanent_path(slug), to: PublishedForm
  defdelegate permanent_url(slug), to: PublishedForm
  defdelegate base_url(), to: PublishedForm
  defdelegate subdomain_slug(host), to: PublishedForm
  defdelegate origin_of(url), to: PublishedForm
  defdelegate available_login_methods(org, content), to: PublishedForm

  defp manage(actor, org, fun) do
    Repo.transact(fn ->
      with {:ok, organization} <- Organizations.lock(org) do
        if Access.operator(actor) == :ok do
          fun.(organization)
        else
          with {:ok, _} <- Access.authorize(actor, org, :manage), do: fun.(organization)
        end
      end
    end)
  end

  defp activate(actor, organization, page, version) do
    with {:ok, _} <- Organizations.set_catalog_public(actor, organization.id, true),
         {:ok, _} <- Repo.update(change(page, version_id: version.id)),
         {:ok, _} <- Audit.record(actor, organization.id, "publication.activated", version.id) do
      url =
        case SiteAddresses.ready_url(organization.id) do
          {:ok, ready} -> ready
          _ -> permanent_url(organization.slug)
        end

      {:ok, %{version: version.id, url: url}}
    end
  end

  defp validate(%{"origins" => origins, "paths" => paths, "blocks" => blocks} = content)
       when is_list(origins) and is_list(paths) and is_map(blocks) do
    valid_origins =
      Enum.all?(origins, &(is_binary(&1) and PublishedForm.safe_url?(&1) and origin_of(&1) == &1))

    if Map.keys(content) -- Map.keys(@defaults) == [] and valid_origins and
         paths != [] and paths -- @paths == [] and Map.keys(blocks) -- @blocks == [] and
         Enum.all?(Map.values(blocks), &is_map/1) and is_map(content["theme"]) and
         is_list(content["fields"]) and Enum.all?(content["fields"], &is_map/1) and
         is_list(content["consents"]) and valid_consents?(content["consents"]) and
         Enum.all?(
           ~w(branding contact_required telegram email_login vk call sms),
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

  defp validate(_), do: {:error, :invalid_publication}

  defp valid_consents?(definitions) do
    Enum.all?(definitions, fn
      %{"purpose" => purpose, "version" => version, "required" => required} ->
        is_binary(purpose) and byte_size(purpose) in 1..80 and is_binary(version) and
          byte_size(version) in 1..80 and is_boolean(required)

      _ ->
        false
    end) and
      length(definitions) == length(Enum.uniq_by(definitions, & &1["purpose"]))
  end
end
