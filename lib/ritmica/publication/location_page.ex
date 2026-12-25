defmodule Ritmica.Publication.LocationPage do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.{Access, Audit, Organizations, Repo, SiteAddresses}

  alias Ritmica.Publication.{
    Branding,
    Draft,
    LegacyTransition,
    Page,
    PublishedForm,
    Version,
    Versions
  }

  def resolve(actor, org, form) when is_integer(form) do
    Access.run_in_block(actor, org, :publication, :online_booking, fn member ->
      with {page, version} <- Repo.one(where(inventory(org), [p], p.id == ^form)),
           [id] <- scope(page, version) || [],
           {:ok, _} <- Access.branch(member, id) do
        {:ok, id}
      else
        nil -> {:error, :not_found}
        {:error, _} -> {:error, :forbidden}
        _ -> {:error, :choose_location}
      end
    end)
  end

  def resolve(_, _, _), do: {:error, :not_found}

  def read(actor, org, id) do
    Access.run_in_block(actor, org, :publication, :online_booking, fn member ->
      with {:ok, _branch} <- Access.branch(member, id) do
        info = info(Organizations.booking_location(org, id, false))

        if member.role == :owner do
          case source(org, id) do
            {:ok, page} -> {:ok, snapshot(page, id, info)}
            {:error, :review} -> {:ok, Map.put(Map.delete(info, :company), :status, :review)}
          end
        else
          {:ok, Map.put(Map.delete(info, :company), :status, :viewer)}
        end
      end
    end)
  end

  def with_booking_check(actor, org, id, callback) do
    Access.run_in_block(actor, org, :publication, :online_booking, fn member ->
      case Access.branch(member, id) do
        {:ok, branch} ->
          location = Organizations.booking_location(org, id, false)

          with {:ok, ref} <- check_reference(location, member.role),
               do: with_booking_catalog(ref, branch, callback)

        {:error, _} ->
          {:error, :forbidden}
      end
    end)
  end

  defp check_reference(%{booking_visible: false}, _role), do: {:error, :not_visible}

  defp check_reference(%{id: id, company: company} = location, role) do
    case info(location) do
      %{reason: nil, url: url} when is_binary(url) ->
        {:ok, {company.slug, {:branch, :primary, id}, nil}}

      %{reason: :address_not_ready} when role == :owner ->
        # Match the permanent URL shown by the local demo editor.
        with true <- Application.get_env(:ritmica, :demo_home, false),
             true <- company.catalog_public,
             {:ok, %{id: form}} when is_integer(form) <- source(company.id, id) do
          {:ok, {company.slug, {:branch, {:id, form}, id}, nil}}
        else
          _ -> {:error, :unavailable}
        end

      _ ->
        {:error, :unavailable}
    end
  end

  defp with_booking_catalog(ref, branch, callback) do
    PublishedForm.with_version(ref, fn org, _, version ->
      if Ritmica.Publication.BookingOptions.individual?(version.content) do
        with {:ok, catalog} <- PublishedForm.catalog(org, version.content) do
          offers =
            Enum.filter(catalog.offerings, fn offer ->
              offer.branch.id == branch.id and offer.service[:service_type] != "group"
            end)

          callback.(org, branch, ref, version.content, offers)
        end
      else
        callback.(org, branch, ref, version.content, [])
      end
    end)
  end

  def save(actor, org, id, expected, values, pending \\ nil) do
    Access.run_in_block(
      actor,
      org,
      :publication,
      :online_booking,
      fn member ->
        with :owner <- member.role,
             true <- is_map(values),
             {:ok, branch} <- Access.branch(member, id),
             {:ok, page} <- source(org, id),
             %{booking_visible: old} = location <- Organizations.booking_location(org, id, true),
             ^expected <- stamp(page, id, old),
             visible = Map.get(values, "visible", to_string(old)),
             {:ok, content} <- settings(page, id, values),
             :ok <- validate_cover(page, content, pending),
             {:ok, address} <- SiteAddresses.ready_url(org),
             {:ok, _} <- SiteAddresses.ensure_branch_path(org, id, branch.name),
             :ok <- visibility(actor, member, id, old, visible),
             :ok <- SiteAddresses.publish_branch_path(org, id),
             {:ok, saved} <- Draft.persist(actor, page, content),
             :ok <- Ritmica.Publication.Media.attach_cover(actor, saved, pending),
             {:ok, _} <- if(saved == page, do: {:ok, page}, else: release(actor, saved, address)) do
          {:ok,
           snapshot(
             Repo.reload!(saved),
             id,
             info(%{location | booking_visible: visible == "true"})
           )}
        else
          {:error, _} = error -> error
          role when is_atom(role) -> {:error, :forbidden}
          _ -> {:error, :stale}
        end
      end,
      "FOR NO KEY UPDATE"
    )
  end

  # One row per live form. Withdrawn publications retain their last scope.
  defp inventory(org) do
    last =
      from(v in Version,
        where: v.organization_id == ^org and v.form_id == parent_as(:page).id,
        where: is_nil(parent_as(:page).version_id) or v.id == parent_as(:page).version_id,
        order_by: [desc: v.number],
        limit: 1
      )

    from(p in Page,
      as: :page,
      left_lateral_join: v in subquery(last),
      on: true,
      where: p.organization_id == ^org and is_nil(p.archived_at),
      select: {p, v}
    )
  end

  defp scope(page, nil), do: page.draft["branch_ids"]

  defp scope(page, version) do
    if version.content["branch_ids"] == page.draft["branch_ids"],
      do: version.content["branch_ids"]
  end

  defp source(org, id) do
    binding = Ritmica.PublicURL.demo_form_id(org, id)

    candidates =
      if binding, do: where(inventory(org), [p], p.id == ^binding), else: inventory(org)

    candidates
    |> where(
      [p, v],
      fragment("?->'branch_ids' = jsonb_build_array(?::bigint)", p.draft, ^id) or
        fragment("?->'branch_ids' = jsonb_build_array(?::bigint)", v.content, ^id)
    )
    |> limit(2)
    |> Repo.all()
    |> case do
      [] when is_nil(binding) ->
        slug = "location-" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)

        {:ok,
         %Page{
           organization_id: org,
           slug: slug,
           default_path: false,
           name: "Онлайн-запись • #{id}"
         }}

      [{page, version}] ->
        if scope(page, version) == [id] and not is_nil(version) and
             page.version_id == version.id and page.revision == version.draft_revision and
             version.content["booking_page"] == true and
             Map.drop(version.content, ~w(booking_page legacy_booking_api)) == page.draft and
             LegacyTransition.page_blockers(page.draft) == [],
           do: {:ok, page},
           else: {:error, :review}

      _ ->
        {:error, :review}
    end
  end

  defp info(%{id: id, booking_visible: visible, company: company}) do
    org = company.id

    case SiteAddresses.location_link(org, id) do
      {:ok, url} ->
        reason =
          cond do
            not company.catalog_public ->
              :catalog_closed

            not Enum.any?(SiteAddresses.branch_paths_for(org), &(&1.branch_id == id)) ->
              :unpublished

            true ->
              nil
          end

        %{url: url, visible: visible, reason: reason, company: company}

      {:error, reason} ->
        %{url: nil, visible: visible, reason: reason, company: company}
    end
  end

  defp empty?(%{visible: true, reason: nil, company: company}, %{id: form}, draft)
       when not is_nil(form) do
    match?({:ok, %{offerings: []}}, PublishedForm.catalog(company, draft))
  end

  defp empty?(_, _, _), do: false

  defp visibility(actor, member, id, old, value) do
    visible = value == "true"

    if visible == old,
      do: :ok,
      else: Organizations.set_booking_visibility(actor, member, id, visible)
  end

  defp stamp(page, id, visible),
    do: {page.organization_id, id, page.id, page.revision, page.version_id, visible}

  defp snapshot(page, id, info) do
    info =
      if Application.get_env(:ritmica, :demo_home, false) && page.id &&
           info.reason == :address_not_ready do
        url = "http://127.0.0.1:4000" <> PublishedForm.permanent_path(info.company.slug, page)

        %{
          info
          | url: url,
            reason: if(info.company.catalog_public, do: nil, else: :catalog_closed)
        }
      else
        info
      end

    values =
      Map.new(Branding.headings(), fn {key, choices} ->
        {key, get_in(page.draft, ["theme", key]) || hd(choices)}
      end)

    draft = initial(page, id)
    theme = draft["theme"]
    colors = Branding.page_colors(theme)

    values =
      values
      |> Map.merge(colors)
      |> Map.put(
        "cover",
        get_in(theme, ["media", "cover", "id"]) || get_in(theme, ["media", "background", "id"])
      )

    %{
      status: :editor,
      empty: empty?(info, page, draft),
      stamp: stamp(page, id, info.visible),
      values:
        values
        |> Map.put("visible", to_string(info.visible))
        |> Map.put("address_visible", to_string(Map.get(draft, "address_visible", true))),
      url: info.url,
      visible: info.visible,
      reason: info.reason,
      new: is_nil(page.id),
      draft: draft,
      form: page.id,
      revision: page.revision || 1
    }
  end

  defp initial(page, id) do
    page.draft ||
      Map.merge(Draft.defaults(), %{
        "branch_ids" => [id],
        "form_type" => "classic",
        "guest_only" => true,
        "vk" => false,
        "call" => false,
        "sms" => false,
        "fields" => Draft.defaults()["fields"] ++ [%{"key" => "comment", "required" => false}],
        "paths" => ["service_first", "performer_first"]
      })
  end

  defp settings(page, id, values) when is_map(values), do: configure(initial(page, id), values)
  defp settings(_, _, _), do: {:error, :invalid_settings}

  def configure(draft, values) do
    previous = draft["theme"]
    media = previous["media"] || %{}
    current = media["cover"] || media["background"]
    cover = Map.get(values, "cover", current["id"])
    fields = Map.drop(values, ~w(cover visible address_visible))
    address_visible = Map.get(draft, "address_visible", true)
    address_setting = Map.get(values, "address_visible", to_string(address_visible))

    if Map.get(values, "visible", "true") in ["true", "false"] and
         address_setting in ["true", "false"] and
         Map.keys(fields) -- ~w(performers services icon_color button_color gradient_color) == [] and
         Enum.all?(fields, fn {k, v} ->
           is_binary(v) and
             (not Map.has_key?(Branding.headings(), k) or v in Branding.headings()[k])
         end) and
         (is_nil(cover) or match?({:ok, _}, Ecto.UUID.cast(cover))) do
      theme =
        Enum.reduce(fields, previous, fn
          {k, ""}, acc -> Map.delete(acc, k)
          {k, v}, acc -> Map.put(acc, k, v)
        end)

      theme =
        if cover == current["id"] do
          theme
        else
          other = Map.drop(media, ~w(background cover))

          updated =
            if cover,
              do: Map.put(other, "cover", Ritmica.Publication.Appearance.frames(cover, "cover")),
              else: other

          theme |> Map.put("media", updated) |> Map.delete("background_mode")
        end

      content = Map.put(draft, "theme", theme)
      show_address = address_setting == "true"

      content =
        if show_address == address_visible,
          do: content,
          else: Map.put(content, "address_visible", show_address)

      with :ok <- Branding.validate(theme, previous), do: Draft.validate(content)
    else
      {:error, :invalid_settings}
    end
  end

  defp validate_cover(page, content, nil),
    do: Ritmica.Publication.Media.validate(page.id, content)

  defp validate_cover(page, content, %{id: id}) do
    if get_in(content, ["theme", "media", "cover", "id"]) == id,
      do:
        Ritmica.Publication.Media.validate(
          page.id,
          update_in(content, ["theme", "media"], &Map.delete(&1, "cover"))
        ),
      else: {:error, :invalid_media}
  end

  def preview(actor, org, token) do
    with {:ok, {branch, form, revision, content, pending}} <-
           Ritmica.Publication.EditorPreview.fetch(token, {actor, org, :location}),
         {:ok, %{status: :editor, form: ^form, revision: ^revision}} <- read(actor, org, branch) do
      {:ok, {form, revision, content, pending}}
    else
      _ -> {:error, :not_found}
    end
  end

  # Do not activate a company-wide primary or change the legacy /form path.
  defp release(actor, page, address) do
    url = PublishedForm.address_url(address, page)

    with {:ok, content} <- Versions.release_content(page),
         {:ok, version} <-
           Versions.insert(
             actor,
             page,
             page.revision,
             Ecto.UUID.generate(),
             url,
             Map.put(content, "booking_page", true)
           ),
         {:ok, _} <- Repo.update(Ecto.Changeset.change(page, version_id: version.id)),
         {:ok, _} <-
           Audit.record(actor, page.organization_id, "publication.activated", version.id) do
      {:ok, version}
    end
  end
end
