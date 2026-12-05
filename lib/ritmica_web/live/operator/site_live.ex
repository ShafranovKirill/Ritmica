defmodule RitmicaWeb.SiteLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  alias Ritmica.{Organizations, Publication, SiteAddresses, Workplace}
  alias RitmicaWeb.SiteLive.SiteReview

  @impl true
  def mount(_, _, socket),
    do: {:ok, assign(socket, data: nil, notice: nil, site_review: nil, version_preview: nil)}

  @impl true
  def handle_params(%{"id" => raw} = params, _, socket) do
    {:noreply,
     socket
     |> assign(
       org: id(raw),
       form_id: if(Map.has_key?(params, "form"), do: id(params["form"]) || 0),
       notice: nil,
       site_review: nil,
       version_preview: nil
     )
     |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket) do
    {:noreply, socket |> assign(site_review: nil, version_preview: nil) |> refresh()}
  end

  @impl true
  def handle_event(event, params, socket) do
    %{actor: actor, work_token: token} = socket.assigns

    case Workplace.authenticate(token, "operator") do
      {:ok, %{account_id: ^actor}} -> command(event, params, socket)
      _ -> {:noreply, redirect(socket, to: "/operator/sign-in")}
    end
  end

  defp command(
         "claim",
         %{"kind" => kind, "host" => host},
         %{assigns: %{actor: actor, data: %{org: org}}} = socket
       )
       when kind in ["subdomain", "custom"] do
    kind = if kind == "subdomain", do: :subdomain, else: :custom
    outcome(socket, SiteAddresses.claim(actor, org, kind, host))
  end

  defp command(
         event,
         %{"id" => id},
         %{assigns: %{actor: actor, data: %{org: org}}} = socket
       )
       when event in ["verify", "primary"] do
    with {:ok, id} <- id_param(id) do
      result =
        if event == "verify",
          do: SiteAddresses.verify(actor, org, id),
          else: SiteAddresses.set_primary(actor, org, id, socket.assigns.data.primary_address_id)

      outcome(socket, result)
    else
      error -> outcome(socket, error)
    end
  end

  defp command(
         "ready",
         %{"revision" => revision, "reason" => reason},
         %{assigns: %{actor: actor, data: %{org: org}, site_review: review}} = socket
       ) do
    with {:ok, revision} <- id_param(revision) do
      outcome(socket, SiteReview.ready(review, actor, org, revision, reason))
    else
      error -> outcome(socket, error)
    end
  end

  defp command("review", _, socket) do
    socket = refresh(socket)

    review =
      case socket.assigns.data do
        %{page: %{} = page, org: org, catalog: catalog} ->
          SiteReview.draft(org, page, catalog)

        _ ->
          nil
      end

    {:noreply, assign(socket, site_review: review, version_preview: nil, notice: nil)}
  end

  defp command(
         "publish",
         %{"revision" => revision},
         %{assigns: %{actor: actor, data: %{org: org}, site_review: review}} =
           socket
       )
       when not is_nil(review) do
    with {:ok, expected} <- id_param(revision),
         {:ok, result} <- SiteReview.publish(review, actor, org, expected) do
      socket = refresh(socket)
      current = socket.assigns.data && socket.assigns.data.published

      notice =
        if current && current.id == result.version,
          do: gettext("Версия %{current_number} опубликована.", current_number: current.number),
          else: gettext("Выпуск уже был выполнен. Проверьте текущую версию.")

      {:noreply, assign(socket, notice: notice)}
    else
      error -> outcome(socket, error)
    end
  end

  defp command(
         "version-preview",
         %{"id" => raw},
         %{assigns: %{actor: actor, data: %{org: org, page: %{} = page}}} = socket
       ) do
    with {:ok, version} <- id_param(raw),
         {:ok, preview} <-
           SiteReview.version(actor, org, page, version, socket.assigns.data.catalog) do
      {:noreply,
       assign(socket,
         site_review: nil,
         version_preview: preview,
         notice: nil
       )}
    else
      error -> outcome(socket, error)
    end
  end

  defp command(
         "rollback",
         %{"id" => raw},
         %{
           assigns: %{
             actor: actor,
             data: %{org: org},
             version_preview: preview
           }
         } = socket
       ) do
    with {:ok, version} <- id_param(raw),
         {:ok, _} <- SiteReview.rollback(preview, actor, org, version) do
      {:noreply,
       socket
       |> refresh()
       |> assign(version_preview: nil, notice: gettext("Версия восстановлена."))}
    else
      error -> outcome(socket, error)
    end
  end

  defp command(
         "unpublish",
         _,
         %{assigns: %{actor: actor, data: %{org: org, page: %{} = page}}} = socket
       ) do
    case Publication.unpublish(actor, org, page.id, page.version_id) do
      {:ok, _} ->
        {:noreply,
         socket
         |> refresh()
         |> assign(
           site_review: nil,
           version_preview: nil,
           notice: gettext("Форма снята с публикации.")
         )}

      error ->
        outcome(socket, error)
    end
  end

  defp command("primary-form", %{"id" => raw}, %{assigns: %{actor: actor, org: org}} = socket) do
    with {:ok, form_id} <- id_param(raw) do
      outcome(socket, Publication.set_primary(actor, org, form_id))
    else
      error -> outcome(socket, error)
    end
  end

  defp command(_, _, socket), do: {:noreply, refresh(socket)}

  defp refresh(
         %{assigns: %{actor: actor, org: org, form_id: form_id, work_token: token}} = socket
       ) do
    case Workplace.authenticate(token, "operator") do
      {:ok, %{account_id: ^actor}} ->
        case load(actor, org, form_id) do
          {:ok, data} ->
            assign(socket, data: data)

          _ ->
            assign(socket,
              data: nil,
              site_review: nil,
              version_preview: nil,
              notice: gettext("Объект недоступен.")
            )
        end

      _ ->
        redirect(socket, to: "/operator/sign-in")
    end
  end

  defp load(actor, id, form_id) do
    with true <- is_integer(id),
         {:ok, org} <- Organizations.get_for_operator(actor, id),
         true <- RitmicaWeb.PublicationLive.enabled?(org),
         {:ok, addresses} <- SiteAddresses.list(actor, id),
         {:ok, forms} <- Publication.list_forms(actor, id),
         {:ok, versions} <- Publication.versions(actor, id, form_id),
         {:ok, catalog} <- Publication.preview_catalog(actor, id) do
      page =
        case Publication.preview(actor, id, form_id) do
          {:ok, page} -> page
          _ -> nil
        end

      ready_url =
        case SiteAddresses.ready_url(id) do
          {:ok, url} -> url
          _ -> nil
        end

      current = Enum.find(versions.versions, &(&1.id == versions.current))
      published = if org.catalog_public && current, do: Map.put(current, :url, page.url)

      {:ok,
       %{
         org: id,
         name: org.name,
         enabled_blocks: org.enabled_blocks,
         addresses: addresses,
         primary_address_id: Enum.find_value(addresses, &(&1.primary && &1.id)),
         primary_host: Enum.find_value(addresses, &(&1.primary && &1.host)),
         suggested_slug: org.requested_site_slug || org.slug,
         requested_slug: org.requested_site_slug,
         forms: forms,
         page: page,
         versions: versions.versions,
         catalog: catalog,
         ready_url: ready_url,
         published: published
       }}
    else
      _ -> {:error, :not_found}
    end
  end

  defp ready_address?(address),
    do: Enum.all?([address.ownership, address.dns, address.https], &(&1 == :verified))

  defp outcome(socket, {:ok, _}),
    do: {:noreply, socket |> refresh() |> assign(notice: gettext("Сохранено."))}

  defp outcome(socket, {:error, reason}) do
    {:noreply, socket |> refresh() |> assign(notice: error_text(reason))}
  end

  defp error_text({:stale, _}), do: gettext("Данные изменились. Откройте актуальную версию.")

  defp error_text(reason)
       when reason in [
              :address_not_ready,
              :address_unavailable,
              :reserved_address,
              :invalid_address,
              :stale_address,
              :verification_unavailable
            ],
       do: SiteAddresses.error_message(reason)

  defp error_text(:version_unavailable),
    do: gettext("Откройте нужную версию и повторите действие.")

  defp error_text(:invalid_individual_selection),
    do: Ritmica.Publication.IndividualScenario.release_error()

  defp error_text(:publication_not_ready), do: gettext("Эта ревизия ещё не согласована.")

  defp error_text(reason),
    do:
      Ritmica.Publication.ConditionalPaths.error_message(reason) ||
        gettext("Проверьте данные операции.")

  defp id_param(raw) do
    case id(raw) do
      nil -> {:error, :invalid_input}
      value -> {:ok, value}
    end
  end
end
