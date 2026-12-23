defmodule RitmicaWeb.PublicationLive do
  import RitmicaWeb.PublicationLive.BookingDraft
  import RitmicaWeb.PublicationLive.DraftPreview
  import RitmicaWeb.PublicationLive.PublicationRead
  @moduledoc false
  import RitmicaWeb.PublicationNavigation
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]

  alias Ritmica.{
    ClientLogin,
    Publication,
    SiteAddresses
  }

  alias Ritmica.Publication.{BookingOptions, PathMessages}
  alias Ritmica.Publication.{IndividualSettings, Appearance, FormOrigin}
  alias RitmicaWeb.{BookingAppearance, BookingEmbed, PublicPage}

  defp localized_methods(),
    do: [
      {"call", gettext("Звонок")},
      {"sms", "SMS"},
      {"vk", "VK ID"},
      {"telegram", "Telegram Login"},
      {"email_login", "Email"}
    ]

  defp localized_tabs(),
    do: [
      {"page", gettext("Страница записи")},
      {"scenario", gettext("Сценарий")},
      {"fields", gettext("Поля и согласия")},
      {"login", gettext("Способы входа")},
      {"theme", gettext("Оформление")},
      {"layout", gettext("Макет сайта")},
      {"links", gettext("Ссылки и встраивание")},
      {"preview", gettext("Предпросмотр")}
    ]

  @impl true
  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(
       data: nil,
       notice: nil,
       values: nil,
       revision: nil,
       fields: localized_fields(),
       methods: localized_methods(),
       selection: %{},
       embed: "button",
       placement: %{},
       cover_frame: nil,
       device: "phone",
       media_task: nil,
       logo_error: nil,
       crop: nil,
       creating: nil,
       creation: %{},
       creation_error: nil,
       live_preview: nil,
       preview_error: nil,
       preview_options: %{}
     )
     |> allow_upload(:logo,
       accept: ~w(.png .jpg .jpeg .webp),
       max_file_size: Appearance.logo_max_bytes(),
       auto_upload: true,
       progress: &media_progress/3
     )
     |> allow_upload(:background,
       accept: ~w(.png .jpg .jpeg .webp),
       max_file_size: Appearance.max_bytes(),
       auto_upload: true,
       progress: &media_progress/3
     )
     |> allow_upload(:cover,
       accept: ~w(.png .jpg .jpeg .webp),
       max_file_size: Appearance.max_bytes(),
       auto_upload: true,
       progress: &media_progress/3
     )}
  end

  @impl true
  def handle_params(%{"org" => raw} = params, _, socket) do
    org = id(raw)
    form_id = if Map.has_key?(params, "form"), do: id(params["form"]) || 0

    branch_id = if Map.has_key?(params, "branch"), do: id(params["branch"]) || 0
    selected = socket.assigns.data

    same_form? = socket.assigns[:form_id] == form_id || (selected && selected.form_id == form_id)

    same_branch? =
      socket.assigns[:branch_id] == branch_id ||
        (selected && selected.workspace_branch && selected.workspace_branch.id == branch_id)

    socket =
      if socket.assigns[:org] == org && same_form? && same_branch? do
        socket
      else
        if socket.assigns.live_preview, do: Ritmica.Publication.clear_preview()

        socket =
          Enum.reduce([:logo, :background, :cover], socket, fn kind, acc ->
            Enum.reduce(acc.assigns.uploads[kind].entries, acc, &cancel_upload(&2, kind, &1.ref))
          end)

        assign(socket,
          values: nil,
          revision: nil,
          selection: %{},
          embed: "button",
          placement: %{},
          notice: nil,
          cover_frame: nil,
          media_task: nil,
          crop: nil,
          logo_error: nil,
          live_preview: nil,
          preview_error: nil,
          preview_options: %{}
        )
      end

    {:noreply,
     socket
     |> assign(
       org: org,
       form_id: form_id,
       branch_id: branch_id,
       workspace_branch_id: branch_id,
       tab: params["tab"] || "page"
     )
     |> refresh()
     |> update_live_preview()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_event(event, params, socket) do
    socket = refresh(socket)
    socket = if socket.assigns.data, do: command(event, params, socket), else: socket
    {:noreply, update_live_preview(socket)}
  end

  defp command("choose-link", params, %{assigns: %{data: %{published: %{url: _}}}} = socket) do
    selection =
      params
      |> Map.take(~w(branch_id service_id performer_id))
      |> Enum.reject(fn {_, value} -> value == "" end)
      |> Map.new()
      |> then(&Map.merge(&1, socket.assigns.data.link_selection))

    case Publication.selection(socket.assigns.org, socket.assigns.data.catalog, selection) do
      {:ok, _} ->
        embed =
          if params["embed"] in ~w(button modal inline groups),
            do: params["embed"],
            else: "button"

        placement =
          Map.take(params, ~w(trigger corner panel motion source language target
            utm_source utm_medium utm_campaign utm_content utm_term campaign_id))

        placement =
          if Enum.any?(
               placement_targets(socket.assigns.data),
               &(elem(&1, 1) == placement["target"])
             ),
             do: placement,
             else: Map.delete(placement, "target")

        assign(socket, selection: selection, embed: embed, placement: placement, notice: nil)

      _ ->
        assign(socket,
          selection: %{},
          notice: gettext("Выбранная комбинация отсутствует в публичном каталоге.")
        )
    end
  end

  defp command(event, params, %{assigns: %{data: %{editor: true}}} = socket) do
    edit(event, params, socket)
  end

  defp command(_, _, socket), do: socket

  defp edit("choose-form-type", %{"form" => %{"type" => type}}, socket)
       when type in ~w(classic custom),
       do: assign(socket, creating: type)

  defp edit("cancel-create-form", _, socket),
    do: assign(socket, creating: nil, creation_error: nil)

  defp edit("change-create-form", %{"form" => params}, socket),
    do: assign(socket, creation: params, creation_error: nil)

  defp edit("editor-section", %{"section" => section}, socket) do
    %{data: data, live_action: role} = socket.assigns

    if Enum.any?(editor_tabs(data), &(elem(&1, 0) == section)),
      do: push_patch(socket, to: editor_path(role, data, section)),
      else: socket
  end

  defp edit("move-booking-step", %{"step" => step} = params, socket) do
    update(socket, :values, fn values ->
      with %{"order" => order, "format" => format} <- values["individual"],
           true <- format in ~w(menu steps),
           source when is_integer(source) <- Enum.find_index(order, &(&1 == step)),
           target when is_integer(target) <- step_position(order, source, params),
           true <- target in 0..2 do
        put_in(
          values,
          ["individual", "order"],
          order |> List.delete_at(source) |> List.insert_at(target, step)
        )
      else
        _ -> values
      end
    end)
  end

  defp edit("add-booking-link", _, socket) do
    update(socket, :values, fn values ->
      update_in(values, ["individual", "links"], fn links ->
        if length(links) < 30, do: links ++ [%{"mode" => "suggest"}], else: links
      end)
    end)
  end

  defp edit("remove-booking-link", %{"index" => index}, socket) do
    if index in Enum.map(0..29, &to_string/1) do
      update(
        socket,
        :values,
        &update_in(&1, ["individual", "links"], fn links ->
          List.delete_at(links, String.to_integer(index))
        end)
      )
    else
      socket
    end
  end

  defp edit("create-form", %{"form" => params}, socket) do
    socket = assign(socket, creation: params)
    ids = params |> Map.get("branch_ids", []) |> List.wrap() |> Enum.map(&id/1)
    params = Map.put(params, "branch_ids", ids)
    %{actor: actor, org: org, data: data, live_action: role} = socket.assigns

    case Publication.create_form(actor, org, params) do
      {:ok, page} ->
        socket
        |> assign(creating: nil, creation: %{}, creation_error: nil)
        |> push_patch(to: editor_path(role, %{data | form_id: page.id}, "scenario"))

      {:error, %Ecto.Changeset{}} ->
        assign(socket, creation_error: gettext("Этот адрес формы уже используется."))

      _ ->
        assign(socket, creation_error: gettext("Проверьте название, адрес, тип и локации формы."))
    end
  end

  defp edit("device", %{"value" => device}, socket) when device in ~w(phone desktop),
    do: assign(socket, device: device)

  defp edit("page-colors", %{"value" => action}, socket) do
    update(socket, :values, fn values ->
      case action do
        "add" ->
          Map.put(values, "gradient_color", "#515151")

        "remove" ->
          Map.put(values, "gradient_color", "")

        "reset" ->
          Map.merge(values, %{
            "icon_color" => "",
            "button_color" => "",
            "gradient_color" => "",
            "selection_color" => "",
            "color" => "#292929"
          })

        _ ->
          values
      end
    end)
  end

  defp edit("cover-frame", %{"frame" => frame, "form" => form}, socket) do
    if socket.assigns.tab == "page" and id(form) == socket.assigns.data.form_id,
      do: assign(socket, cover_frame: frame),
      else: socket
  end

  defp edit(
         "change",
         %{"_target" => ["sample_" <> key = sample], "settings" => values} = params,
         socket
       )
       when key in ~w(icon_color button_color gradient_color),
       do: edit("change", %{"settings" => Map.put(values, key, params[sample])}, socket)

  defp edit("change", %{"settings" => values}, socket),
    do: assign(socket, values: submitted_values(socket, values), notice: nil)

  defp edit("add-consent", params, socket) do
    update(socket, :values, fn values ->
      rows = values["consents"]
      purpose = if params["purpose"] in ~w(analytics marketing), do: params["purpose"]

      if length(rows) < 12 and (is_nil(purpose) or !Enum.any?(rows, &(&1["purpose"] == purpose))),
        do: Map.put(values, "consents", rows ++ [%{"purpose" => purpose}]),
        else: values
    end)
  end

  defp edit("remove-consent", %{"index" => index}, socket) do
    case Integer.parse(index) do
      {index, ""} when index in 0..11 ->
        update(
          socket,
          :values,
          &Map.update!(&1, "consents", fn rows -> List.delete_at(rows, index) end)
        )

      _ ->
        socket
    end
  end

  defp edit("preview-options", params, socket),
    do:
      assign(socket,
        preview_options:
          Map.take(
            params,
            ~w(container example branch_id service_id performer_id target panel viewport language)
          )
      )

  defp edit(event, params, socket)
       when event in ~w(cancel-media crop-media remove-media cancel-crop reset-crop change-crop apply-crop cancel-logo remove-logo reset-color),
       do: __MODULE__.AppearanceEditor.edit(event, params, socket)

  defp edit("ready", %{"revision" => raw}, socket) do
    %{data: data, actor: actor, org: org, values: values, revision: revision} = socket.assigns

    with true <-
           socket.assigns.live_action == :staff && data.org.id == org && data.page &&
             socket.assigns.tab == "preview" && revision == data.page.revision &&
             values == values(data) && socket.assigns.uploads.logo.entries == [] &&
             !media_pending?(socket),
         ^revision <- id(raw),
         {:ok, _} <- Publication.mark_ready(actor, org, data.page.id, revision, nil) do
      socket |> refresh() |> assign(notice: gettext("Черновик готов к выпуску."))
    else
      {:error, :invalid_individual_selection} ->
        assign(socket, notice: PathMessages.release_error())

      {:error, reason} ->
        assign(socket,
          notice:
            PathMessages.error_message(reason) ||
              gettext("Сохраните актуальный черновик и откройте его предпросмотр.")
        )

      _ ->
        assign(socket,
          notice: gettext("Сохраните актуальный черновик и откройте его предпросмотр.")
        )
    end
  end

  defp edit("reload", _, socket),
    do: socket |> assign(values: nil, revision: nil, notice: nil) |> refresh()

  defp edit("save", %{"settings" => values}, socket) do
    data = socket.assigns.data
    socket = assign(socket, values: submitted_values(socket, values))

    if media_pending?(socket) do
      assign(socket,
        notice: gettext("Завершите загрузку или отмените её, затем сохраните черновик.")
      )
    else
      save(socket, data)
    end
  end

  defp edit(_, _, socket), do: socket

  defp media_pending?(socket) do
    socket.assigns.media_task || socket.assigns.crop ||
      Enum.any?([:background, :cover, :logo], &(socket.assigns.uploads[&1].entries != []))
  end

  defp media_progress(kind, entry, socket) do
    if entry.done? do
      socket = refresh(socket)

      case socket.assigns do
        %{data: %{editor: true, form_id: form}, media_task: nil, actor: actor, org: org}
        when is_integer(form) ->
          frame =
            if kind == :cover and socket.assigns.tab == "page", do: socket.assigns.cover_frame

          name =
            {:booking_media, make_ref(), if(frame, do: "page_cover", else: Atom.to_string(kind))}

          case consume_uploaded_entry(socket, entry, fn %{path: path} ->
                 {:ok, File.read(path)}
               end) do
            {:ok, data} ->
              {:noreply,
               socket
               |> assign(cover_frame: nil, media_task: name, notice: nil, logo_error: nil)
               |> start_async(name, fn ->
                 if frame,
                   do: Publication.upload_cover(actor, org, form, data, frame),
                   else: Publication.upload_media(actor, org, form, Atom.to_string(kind), data)
               end)}

            _ ->
              {:noreply,
               assign(socket, notice: gettext("Загрузка прервалась. Выберите файл ещё раз."))}
          end

        _ ->
          {:noreply, cancel_upload(socket, kind, entry.ref)}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_async({:booking_media, _, kind} = name, result, socket) do
    if socket.assigns.media_task == name do
      socket = socket |> refresh() |> assign(media_task: nil)

      case {socket.assigns.data, result} do
        {%{editor: true}, {:ok, {:ok, id}}} when kind == "page_cover" ->
          {:noreply,
           socket
           |> update(:values, fn values ->
             values =
               if socket.assigns.data.can_create,
                 do: values,
                 else: update_in(values, ["media"], &Map.delete(&1, "background"))

             put_in(values, ["media", "cover"], Appearance.frames(id, "cover"))
           end)
           |> update_live_preview()}

        {%{editor: true}, {:ok, {:ok, id}}} when kind == "logo" ->
          {:noreply,
           socket
           |> update(:values, fn values ->
             values
             |> Map.put("logo", nil)
             |> put_in(["media", "logo"], Appearance.frames(id, kind))
           end)
           |> update_live_preview()}

        {%{editor: true}, {:ok, {:ok, id}}} ->
          {:noreply, assign(socket, crop: %{kind: kind, settings: Appearance.frames(id, kind)})}

        {_, {:ok, {:error, reason}}} when kind == "logo" ->
          {:noreply, assign(socket, logo_error: upload_message(reason))}

        {_, {:ok, {:error, reason}}} ->
          {:noreply, assign(socket, notice: BookingAppearance.error(reason))}

        _ ->
          {:noreply,
           assign(socket, notice: gettext("Загрузка прервалась. Выберите файл ещё раз."))}
      end
    else
      {:noreply, socket}
    end
  end

  defp form_status(form, published) do
    cond do
      published && published.draft_revision == Map.get(form, :revision) ->
        gettext("Версия %{published_number} опубликована", published_number: published.number)

      Map.get(form, :ready_revision) && form.ready_revision == form.revision ->
        gettext("На выпуске")

      published ->
        gettext("Версия %{published_number} опубликована", published_number: published.number)

      true ->
        gettext("Черновик")
    end
  end

  defp form_type(%{"form_type" => "classic"}), do: gettext("Классическая")
  defp form_type(%{"form_type" => "custom"}), do: gettext("Настраиваемая")
  defp form_type(_), do: gettext("Прежний сценарий")

  defp form_branches(form, branches) do
    case form.content["branch_ids"] do
      [_ | _] = ids ->
        branches
        |> Enum.filter(&(&1.id in ids))
        |> Enum.map_join(", ", & &1.name)
        |> case do
          "" -> gettext("Локации недоступны")
          names -> names
        end

      _ ->
        gettext("Все локации")
    end
  end

  defp step_choice("time", _, _), do: gettext("Клиент выбирает время")

  defp step_choice(step, scenario, catalog) do
    case scenario[step <> "_mode"] do
      mode when mode in ~w(fixed suggest) ->
        label = if mode == "fixed", do: gettext("Фиксированный выбор"), else: gettext("Предвыбор")
        key = if step == "service", do: :service, else: :performer
        selected = scenario[step <> "_id"]

        case Enum.find(link_options(catalog, key), fn {_, id} ->
               id != "" && to_string(id) == to_string(selected)
             end) do
          {name, _} -> label <> " " <> name
          nil -> label
        end

      "auto_any" ->
        gettext("Автоматически «Любой»")

      "hide_any" ->
        gettext("Без варианта «Любой»")

      "show_any" ->
        gettext("С вариантом «Любой»")

      _ ->
        gettext("Клиент выбирает")
    end
  end

  defp save(socket, data) do
    values = socket.assigns.values

    with {:ok, content} <- content(values, data, socket.assigns.live_action),
         {:ok, _} <-
           Publication.save_draft(
             socket.assigns.actor,
             data.org.id,
             data.form_id,
             content,
             socket.assigns.revision
           ) do
      socket
      |> assign(values: nil, revision: nil, notice: gettext("Черновик сохранён."))
      |> refresh()
    else
      {:error, {:stale, _}} ->
        assign(socket,
          notice: gettext("Черновик изменился. Сверьте данные и загрузите актуальную ревизию.")
        )

      {:error, {:invalid_branding, _}} ->
        assign(socket, notice: gettext("Проверьте выделенные поля в разделе «Оформление»."))

      {:error, message} when is_binary(message) ->
        assign(socket, notice: message)

      _ ->
        assign(socket,
          notice: gettext("Не удалось сохранить. Проверьте поля, адреса и объём черновика.")
        )
    end
  end

  defp refresh(
         %{
           assigns: %{
             actor: actor,
             org: org,
             live_action: role,
             branch_id: branch_id,
             workspace_branch_id: workspace_branch_id,
             form_id: form_id
           }
         } = socket
       ) do
    case load(actor, org, role, branch_id, form_id, workspace_branch_id) do
      {:ok, data} ->
        socket
        |> assign(
          data: data,
          workspace_branch_id: data.workspace_branch && data.workspace_branch.id
        )
        |> assign(:group_opening_week_empty, group_opening_week_empty?(socket, data))
        |> assign_new_values(data)
        |> assign(:funnel, funnel_report(socket, data))

      _ ->
        assign(socket,
          data: nil,
          values: nil,
          revision: nil,
          notice: gettext("Онлайн-запись недоступна.")
        )
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket,
        data: nil,
        notice: gettext("Не удалось загрузить настройки. Повторите попытку.")
      )
  end

  defp funnel_report(
         %{assigns: %{tab: "links", live_action: :staff, actor: actor, org: org}},
         %{editor: true, published: %{id: form}}
       ) do
    result(Ritmica.Publication.funnel_report(actor, org, form))
  end

  defp funnel_report(_, _), do: nil

  defp funnel_step(step) do
    %{
      "opened" => gettext("Открытие"),
      "booking_kind" => gettext("Вид записи"),
      "branch" => gettext("Локация"),
      "service" => gettext("Услуга"),
      "performer" => gettext("Специалист"),
      "time" => gettext("Время"),
      "details" => gettext("Подробности"),
      "contacts" => gettext("Контакты"),
      "submitted" => gettext("Отправка"),
      "login" => gettext("Вход"),
      "payment" => gettext("Предоплата"),
      "repeat" => gettext("Повтор"),
      "individual_confirmed" => gettext("Подтверждена индивидуальная запись"),
      "group_confirmed" => gettext("Подтверждена групповая запись"),
      "rescheduled" => gettext("Перенос"),
      "cancelled" => gettext("Отмена")
    }[step]
  end

  defp group_opening_week_empty?(
         %{assigns: %{tab: "preview"}},
         %{page: page, preview: preview} = data
       )
       when not is_nil(page) and not is_nil(preview) do
    if data.groups and BookingOptions.group?(page.content) do
      now = DateTime.utc_now()

      not Enum.any?(data.branches, fn branch ->
        offers = BookingOptions.group_offers(page.content, preview.offerings, branch.id)
        today = Ritmica.Organizations.BranchTime.local_date(now, branch)

        offers != [] and
          Ritmica.Publication.session_rows(
            data.org.id,
            branch,
            today,
            Date.add(today, 6),
            offers,
            now,
            false
          ) != []
      end)
    else
      false
    end
  end

  defp group_opening_week_empty?(_, _), do: false

  defp assign_new_values(%{assigns: %{values: nil}} = socket, data) do
    assign(socket,
      values: values(data),
      selection: data.link_selection,
      revision: if(data.page, do: data.page.revision, else: 0)
    )
  end

  defp assign_new_values(socket, _), do: socket

  defp scenario_branch_options(branches) do
    [{gettext("Любой"), ""} | Enum.map(branches, &{&1.name, &1.id})]
  end

  defp editor_tabs(%{editor: true, can_create: false}) do
    Enum.reject(localized_tabs(), &(elem(&1, 0) in ~w(scenario layout theme))) ++
      [{"address", gettext("Адрес и публикация")}]
  end

  defp editor_tabs(_) do
    localized_tabs() ++
      [{"address", gettext("Адрес и публикация")}]
  end

  defp tab(data, requested, role) do
    allowed =
      cond do
        data.editor && data.page -> Enum.map(editor_tabs(data), &elem(&1, 0))
        data.can_create && role == :staff -> ["address"]
        true -> ["links"]
      end

    if requested in allowed, do: requested, else: hd(allowed)
  end

  defp editor_path(_role, data, tab) do
    path(data.org.id, data.workspace_branch && data.workspace_branch.id, %{
      tab: tab,
      form: data.form_id
    })
  end

  defp link(url, params) when map_size(params) == 0, do: url
  defp link(url, params), do: url <> "?" <> URI.encode_query(params)

  defp parsed_origins(value) do
    (value || "")
    |> String.split(~r/\s+/, trim: true)
    |> Enum.map(&FormOrigin.normalize_origin/1)
    |> Enum.uniq()
  end

  defp placement_targets(%{editor: true, published: published}) do
    targets = get_in(published.content, ["individual", "links"]) || %{}
    for key <- Enum.sort(Map.keys(targets)), do: {key, key}
  end

  defp placement_targets(_), do: []

  defp placement_link(url, selection, placement) do
    source = placement["source"]
    language = placement["language"]
    target = placement["target"]

    selection =
      if source in ~w(site widget maps social email ads),
        do: Map.put(selection, "source", source),
        else: selection

    selection =
      if language in ~w(ru en), do: Map.put(selection, "lang", language), else: selection

    campaign =
      placement
      |> Map.take(~w(utm_source utm_medium utm_campaign utm_content utm_term campaign_id))
      |> Map.filter(fn
        {"campaign_id", value} -> Regex.match?(~r/\A[1-9][0-9]{0,17}\z/, value)
        {_, value} -> Regex.match?(~r/\A[A-Za-z0-9_.-]{1,80}\z/, value)
      end)

    url = if target, do: url <> "/l/" <> target, else: url
    link(url, Map.merge(selection, campaign))
  end

  attr(:name, :string, required: true)
  attr(:label, :string, required: true)
  attr(:checked, :boolean, default: false)
  attr(:locked, :boolean, default: false)
  attr(:silent, :boolean, default: false)

  defp toggle(assigns) do
    ~H"""
    <SaladUI.Label.label class="publication-toggle">
      <input :if={@locked} type="hidden" name={@name} value="true" />
      <RitmicaWeb.WorkplaceControls.checkbox role="switch" name={@name} value="true" checked={@checked} disabled={@locked} aria-label={@label} />
      <span :if={!@silent}>{@label}</span>
    </SaladUI.Label.label>
    """
  end

  defp upload_message(:too_large), do: gettext("Файл больше 4 МиБ.")
  defp upload_message(:logo_dimensions), do: gettext("Нужен квадратный логотип от 128 × 128 px.")
  defp upload_message(reason), do: BookingAppearance.error(reason)

  defp previous_theme(data), do: get_in(data.page.content, ["theme"]) || %{}

  defp logo_source(values, role, data) do
    PublicPage.logo_source(values, BookingAppearance.media_path(role, data))
  end
end
