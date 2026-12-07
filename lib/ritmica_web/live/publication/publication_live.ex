defmodule RitmicaWeb.PublicationLive do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveView, log: false

  import Ecto.Query, only: [from: 2]

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]

  alias Ritmica.{
    Access,
    Catalog,
    ClientLogin,
    Organizations,
    Publication,
    SiteAddresses,
    Workplace
  }

  alias Ritmica.Publication.ConditionalPaths
  alias Ritmica.Publication.{IndividualScenario, Media, PublishedForm}
  alias RitmicaWeb.{BookingAppearance, BookingEmbed, PublicPage}
  alias Ritmica.Publication.EditorPreview

  defp localized_scenarios(),
    do: [
      {"service_first", gettext("Пошаговый"), gettext("Услуга, специалист, затем дата и время")},
      {"performer_first", gettext("Сначала специалист"),
       gettext("Специалист, услуга, затем дата и время")},
      {"time_first", gettext("Сначала дата"),
       gettext("Дата, услуга и специалист, затем свободное время")},
      {"preselected", gettext("С предвыбором"), gettext("Услуга или специалист уже выбраны")},
      {"free_order", gettext("Свободный порядок"), gettext("Посетитель сам выбирает порядок")},
      {"group_schedule", gettext("Расписание групп"),
       gettext("Занятия и свободные места по датам")}
    ]

  defp localized_fields(),
    do: [
      {"name", gettext("Имя")},
      {"phone", gettext("Телефон")},
      {"email", "Email"},
      {"comment", gettext("Комментарий")}
    ]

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
      {"scenario", gettext("Сценарий")},
      {"fields", gettext("Поля и согласия")},
      {"login", gettext("Способы входа")},
      {"theme", gettext("Оформление")},
      {"layout", gettext("Макет сайта")},
      {"links", gettext("Ссылки и встраивание")},
      {"preview", gettext("Предпросмотр")}
    ]

  def enabled?(%{role: _} = member),
    do:
      :online_booking in member.enabled_blocks and
        Ritmica.Permissions.available?(member, :publication)

  def enabled?(%{enabled_blocks: blocks}), do: :online_booking in blocks
  def enabled?(_), do: false

  def path(org, branch \\ nil) do
    path = "/admin/organizations/#{org}/online-booking"
    if branch, do: path <> "?branch=#{branch}", else: path
  end

  @impl true
  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(
       data: nil,
       notice: nil,
       values: nil,
       revision: nil,
       scenarios: localized_scenarios(),
       fields: localized_fields(),
       methods: localized_methods(),
       selection: %{},
       embed: "button",
       placement: %{},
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
       max_file_size: Media.logo_max_bytes(),
       auto_upload: true,
       progress: &media_progress/3
     )
     |> allow_upload(:background,
       accept: ~w(.png .jpg .jpeg .webp),
       max_file_size: Media.max_bytes(),
       auto_upload: true,
       progress: &media_progress/3
     )
     |> allow_upload(:cover,
       accept: ~w(.png .jpg .jpeg .webp),
       max_file_size: Media.max_bytes(),
       auto_upload: true,
       progress: &media_progress/3
     )}
  end

  @impl true
  def handle_params(%{"org" => raw} = params, _, socket) do
    org = id(raw)
    form_id = if Map.has_key?(params, "form"), do: id(params["form"]) || 0

    branch_id = id(params["branch"])
    selected = socket.assigns.data

    same_form? = socket.assigns[:form_id] == form_id || (selected && selected.form_id == form_id)

    same_branch? =
      socket.assigns[:branch_id] == branch_id ||
        (selected && selected.branch && selected.branch.id == branch_id)

    socket =
      if socket.assigns[:org] == org && same_form? && same_branch? do
        socket
      else
        if socket.assigns.live_preview, do: EditorPreview.clear()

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
       tab: params["tab"] || "scenario"
     )
     |> refresh()}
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

    if Enum.any?(editor_tabs(role), &(elem(&1, 0) == section)),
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
        assign(socket, creation_error: gettext("Проверьте название, адрес, тип и филиалы формы."))
    end
  end

  defp edit(
         event,
         %{"host" => host},
         %{assigns: %{live_action: :staff, actor: actor, org: org}} = socket
       )
       when event in ~w(check-address request-address) do
    result =
      if event == "check-address",
        do: SiteAddresses.check_subdomain(actor, org, host),
        else: SiteAddresses.request_subdomain(actor, org, host)

    case result do
      {:ok, host} when event == "check-address" ->
        assign(socket, address_check: gettext("Доступен адрес https://%{host}", host: host))

      {:ok, host} ->
        socket
        |> refresh()
        |> assign(
          address_check: gettext("Заявка на https://%{host} передана оператору.", host: host)
        )

      {:error, reason} ->
        assign(socket, address_check: SiteAddresses.error_message(reason))
    end
  end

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

  defp edit("cancel-media", %{"kind" => name, "ref" => ref}, socket)
       when name in ~w(background cover) do
    kind = String.to_existing_atom(name)

    if Enum.any?(socket.assigns.uploads[kind].entries, &(&1.ref == ref)),
      do: cancel_upload(socket, kind, ref),
      else: socket
  end

  defp edit("crop-media", %{"kind" => kind}, socket) when kind in ~w(background cover) do
    case socket.assigns.values["media"][kind] do
      nil -> socket
      settings -> assign(socket, crop: %{kind: kind, settings: settings})
    end
  end

  defp edit("remove-media", %{"kind" => kind}, socket) when kind in ~w(background cover) do
    socket
    |> update(:values, fn values ->
      values = update_in(values, ["media"], &Map.delete(&1, kind))
      if kind == "background", do: Map.put(values, "background_mode", "color"), else: values
    end)
    |> assign(crop: nil)
  end

  defp edit("cancel-crop", _, socket), do: assign(socket, crop: nil)

  defp edit("reset-crop", _, %{assigns: %{crop: %{settings: settings} = crop}} = socket),
    do: assign(socket, crop: %{crop | settings: Media.frames(settings["id"], crop.kind)})

  defp edit(event, %{"crop" => data}, %{assigns: %{crop: crop}} = socket)
       when event in ~w(change-crop apply-crop) and not is_nil(crop) do
    settings =
      Enum.reduce(~w(wide narrow), crop.settings, fn size, settings ->
        frame =
          Map.new([{"x", 0..100}, {"y", 0..100}, {"zoom", 100..300}], fn {axis, range} ->
            {axis, number(get_in(data, [size, axis]), range, get_in(settings, [size, axis]))}
          end)

        Map.put(settings, size, frame)
      end)
      |> then(fn settings ->
        if data["fit"] in ~w(cover contain),
          do: Map.put(settings, "fit", data["fit"]),
          else: settings
      end)
      |> Map.put("shade", number(data["shade"], 0..80, crop.settings["shade"]))

    if event == "apply-crop" do
      socket
      |> update(:values, fn values ->
        values = put_in(values, ["media", crop.kind], settings)

        if crop.kind == "background",
          do: Map.put(values, "background_mode", "photo"),
          else: values
      end)
      |> assign(crop: nil)
    else
      assign(socket, crop: %{crop | settings: settings})
    end
  end

  defp edit("cancel-logo", %{"ref" => ref}, socket), do: cancel_upload(socket, :logo, ref)

  defp edit("remove-logo", _, socket) do
    socket
    |> assign(logo_error: nil)
    |> update(:values, fn values ->
      values |> Map.put("logo", nil) |> update_in(["media"], &Map.delete(&1, "logo"))
    end)
  end

  defp edit("reset-color", %{"key" => key}, socket) when key in ~w(button_color selection_color),
    do: update(socket, :values, &Map.put(&1, key, ""))

  defp edit("ready", %{"revision" => raw}, socket) do
    %{data: data, actor: actor, org: org, values: values, revision: revision} = socket.assigns

    with true <-
           socket.assigns.live_action == :staff && data.org.id == org && data.page &&
             socket.assigns.tab == "preview" && revision == data.page.revision &&
             values == values(data) && socket.assigns.uploads.logo.entries == [] &&
             !media_pending?(socket),
         ^revision <- id(raw),
         {:ok, _} <- Publication.mark_ready(actor, org, data.page.id, revision, nil) do
      socket |> refresh() |> assign(notice: gettext("Черновик передан оператору."))
    else
      {:error, :invalid_individual_selection} ->
        assign(socket, notice: IndividualScenario.release_error())

      {:error, reason} ->
        assign(socket,
          notice:
            ConditionalPaths.error_message(reason) ||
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

  defp number(value, range, fallback) when is_binary(value) do
    case Integer.parse(value) do
      {number, ""} -> if number in range, do: number, else: fallback
      _ -> fallback
    end
  end

  defp number(_, _, fallback), do: fallback

  defp media_progress(kind, entry, socket) do
    if entry.done? do
      socket = refresh(socket)

      case socket.assigns do
        %{data: %{editor: true, form_id: form}, media_task: nil, actor: actor, org: org}
        when is_integer(form) ->
          name = {:booking_media, make_ref(), Atom.to_string(kind)}

          case consume_uploaded_entry(socket, entry, fn %{path: path} ->
                 {:ok, File.read(path)}
               end) do
            {:ok, data} ->
              {:noreply,
               socket
               |> assign(media_task: name, notice: nil, logo_error: nil)
               |> start_async(name, fn ->
                 Media.upload(actor, org, form, Atom.to_string(kind), data)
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
        {%{editor: true}, {:ok, {:ok, id}}} when kind == "logo" ->
          {:noreply,
           socket
           |> update(:values, fn values ->
             values |> Map.put("logo", nil) |> put_in(["media", "logo"], Media.frames(id, kind))
           end)
           |> update_live_preview()}

        {%{editor: true}, {:ok, {:ok, id}}} ->
          {:noreply, assign(socket, crop: %{kind: kind, settings: Media.frames(id, kind)})}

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

  defp update_live_preview(%{assigns: %{data: %{editor: true, page: page} = data}} = socket)
       when not is_nil(page) do
    %{values: current, live_action: role, actor: actor} = socket.assigns

    cond do
      current == values(data) ->
        if socket.assigns.live_preview, do: EditorPreview.clear()
        assign(socket, live_preview: nil, preview_error: nil)

      !changed?(socket, :values) ->
        socket

      true ->
        case content(current, data, role) do
          {:ok, content} ->
            token = EditorPreview.put({actor, data.org.id, page.id, role}, content)
            assign(socket, live_preview: token, preview_error: nil)

          {:error, message} ->
            assign(socket, :preview_error, message)
        end
    end
  end

  defp update_live_preview(socket), do: socket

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
          "" -> gettext("Филиалы недоступны")
          names -> names
        end

      _ ->
        gettext("Все филиалы")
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
          {name, _} -> label <> " · " <> name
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
             work_token: token,
             live_action: role,
             branch_id: branch_id,
             form_id: form_id
           }
         } = socket
       ) do
    case Workplace.authenticate(token, Atom.to_string(role)) do
      {:ok, %{account_id: ^actor}} ->
        case load(actor, org, role, branch_id, form_id) do
          {:ok, data} ->
            socket
            |> assign(:data, data)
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

      _ ->
        socket
        |> assign(data: nil, values: nil)
        |> redirect(to: if(role == :staff, do: "/admin/sign-in", else: "/operator/sign-in"))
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
    result(Ritmica.Publication.Funnel.report(actor, org, form))
  end

  defp funnel_report(_, _), do: nil

  defp funnel_step(step) do
    %{
      "opened" => gettext("Открытие"),
      "booking_kind" => gettext("Вид записи"),
      "branch" => gettext("Филиал"),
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
    if data.groups and ConditionalPaths.group?(page.content) do
      now = DateTime.utc_now()

      not Enum.any?(data.branches, fn branch ->
        offers = ConditionalPaths.group_offers(page.content, preview.offerings, branch.id)
        today = Ritmica.Scheduling.Calendar.local_date(now, branch)

        offers != [] and
          ConditionalPaths.session_rows(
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

  defp load(actor, org, role, branch_id, form_id) when is_integer(org) do
    with {:ok, organization} <- organization(actor, org, role),
         true <- enabled?(organization) do
      branches =
        if role == :staff,
          do: result(Organizations.list_branches(actor, org)) || [],
          else:
            Ritmica.Repo.all(
              from(b in Ritmica.Organizations.Branch,
                where: b.organization_id == ^org,
                order_by: [desc: b.default, asc: b.id]
              )
            )

      branch = Enum.find(branches, &(&1.id == branch_id)) || List.first(branches)
      editor = role == :operator || organization.role == :owner
      forms = if editor, do: result(Publication.list_forms(actor, org)) || [], else: []
      links = published_links(actor, org, role, organization, forms)

      link_forms =
        if editor or is_nil(branch),
          do: links,
          else: Enum.filter(links, &(branch.id in &1.branch_ids))

      page = if editor, do: result(Publication.preview(actor, org, form_id))
      selected_id = form_id || (page && page.id)

      published =
        if selected_id,
          do: Enum.find(link_forms, &(&1.id == selected_id)),
          else: List.first(link_forms)

      form_id = selected_id || (published && published.id)

      link_selection =
        if !editor && branch && published, do: %{"branch_id" => branch.id}, else: %{}

      catalog =
        case published && Catalog.public_catalog(organization.slug) do
          {:ok, catalog} ->
            Enum.filter(catalog.offerings, fn offer ->
              PublishedForm.branch?(published.content, offer.branch.id) &&
                IndividualScenario.allows?(published.content, offer) &&
                (editor || (branch && offer.branch.id == branch.id))
            end)

          _ ->
            []
        end

      preview = if editor, do: result(Publication.preview_catalog(actor, org))
      scenario_catalog = if preview, do: preview.offerings, else: []

      preview =
        if page && preview,
          do: PublishedForm.limit_catalog(preview, page.content),
          else: preview

      {:ok,
       %{
         org: organization,
         addresses:
           if(role == :staff && editor,
             do: result(SiteAddresses.owner_status(actor, org)) || [],
             else: []
           ),
         branches: branches,
         branch: branch,
         page: page,
         form_id: form_id,
         forms: if(editor, do: forms, else: link_forms),
         releases: Map.new(link_forms, &{&1.id, &1}),
         editor: editor && (is_nil(form_id) || !is_nil(page)),
         can_create: editor,
         published: published,
         link_selection: link_selection,
         catalog: catalog,
         groups: :group_classes in organization.enabled_blocks,
         preview: preview,
         scenario_catalog: scenario_catalog,
         release_check:
           if(page && preview,
             do: ConditionalPaths.release(organization, page.content, preview.offerings)
           ),
         payment_policies:
           if(page && preview,
             do: ConditionalPaths.policies(org, page.content, preview.offerings),
             else: []
           ),
         services: link_options((preview && preview.offerings) || [], :service),
         performers: link_options((preview && preview.offerings) || [], :performer)
       }}
    end
  end

  defp load(_, _, _, _, _), do: :error

  defp published_links(_, _, :operator, organization, forms) do
    for page <- forms,
        organization.catalog_public && page.version_id,
        {:ok, _, version} <- [
          PublishedForm.active(organization.id, {:id, page.id})
        ] do
      %{
        id: page.id,
        name: page.name,
        version: version.id,
        number: version.number,
        draft_revision: version.draft_revision,
        content: version.content,
        url: page.url
      }
    end
  end

  defp published_links(actor, org, :staff, _, _),
    do: result(Publication.published_links(actor, org)) || []

  defp organization(actor, org, :operator), do: Organizations.get_for_operator(actor, org)

  defp organization(actor, org, :staff) do
    with {:ok, member} <- Access.authorize(actor, org, :publication),
         {:ok, organization} <- Access.found(Ritmica.Repo.get(Organizations.Organization, org)) do
      permissions =
        Map.take(member, [
          :role,
          :role_profile,
          :custom_role,
          :all_branches,
          :manage_notifications,
          :refund_payments,
          :view_contacts
        ])

      {:ok, Map.merge(organization, permissions)}
    end
  end

  defp result({:ok, page}), do: page
  defp result(_), do: nil

  defp values(data) do
    content = Map.merge(Publication.defaults(), (data.page && data.page.content) || %{})
    theme = content["theme"]
    paths = content["paths"]

    Map.merge(
      Map.take(content, ~w(branding call sms vk telegram email_login)),
      %{
        "form_type" => content["form_type"] || "legacy",
        "locale" => content["locale"] || "ru",
        "analytics_enabled" => content["analytics_enabled"] == true,
        "metrica_enabled" => content["metrica_enabled"] != false,
        "branch_ids" => Enum.map(content["branch_ids"] || [], &to_string/1),
        "individual" => scenario_values(content),
        "conditional" => ConditionalPaths.settings(content),
        "scenario" =>
          Enum.find(paths, &(&1 in Enum.map(localized_scenarios(), fn {key, _, _} -> key end))) ||
            "service_first",
        "groups" => data.groups && "group_schedule" in paths,
        "mode" => if(content["contact_required"], do: "verified", else: "guest"),
        "name" => theme["name"] || "",
        "description" => theme["description"] || "",
        "contacts" => theme["contacts"] || "",
        "phone" => theme["phone"] || "",
        "website" => theme["website"] || "",
        "email" => theme["email"] || "",
        "button_color" => theme["button_color"] || "",
        "selection_color" => theme["selection_color"] || "",
        "show_services" => is_map(content["blocks"]["services"]),
        "show_team" => is_map(content["blocks"]["team"]),
        "services_scope" => block_scope(content, "services"),
        "team_scope" => block_scope(content, "team"),
        "color" => PublicPage.color(theme["color"]),
        "logo" => theme["logo"],
        "media" => theme["media"] || %{},
        "background_mode" =>
          theme["background_mode"] ||
            if(get_in(theme, ["media", "background"]), do: "photo", else: "color"),
        "background_color" => theme["background_color"] || "",
        "palette" => theme["palette"] || "light",
        "service" => to_string(get_in(content, ["blocks", "booking", "service_id"])),
        "performer" => to_string(get_in(content, ["blocks", "booking", "performer_id"])),
        "specific" => get_in(content, ["blocks", "booking", "specific"]) == true,
        "fields" =>
          Map.new(
            content["fields"],
            &{&1["key"], %{"visible" => true, "required" => &1["required"] == true}}
          ),
        "consents" => content["consents"],
        "origins" => Enum.join(content["origins"], "\n")
      }
    )
    |> normalize_values()
  end

  defp submitted_values(socket, values) do
    values
    |> without_unused()
    |> Map.merge(Map.take(socket.assigns.values, ~w(logo media)))
    |> then(fn submitted ->
      Enum.reduce(~w(phone website email button_color selection_color), submitted, fn key, acc ->
        Map.put_new(acc, key, socket.assigns.values[key])
      end)
    end)
    |> Map.put_new("scenario", socket.assigns.values["scenario"])
    |> Map.put_new("locale", socket.assigns.values["locale"])
    |> Map.put_new("analytics_enabled", socket.assigns.values["analytics_enabled"])
    |> Map.put_new("metrica_enabled", socket.assigns.values["metrica_enabled"])
    |> Map.put_new("form_type", socket.assigns.values["form_type"])
    |> Map.put_new("branch_ids", socket.assigns.values["branch_ids"])
    |> Map.put_new("individual", socket.assigns.values["individual"])
    |> Map.put_new("conditional", socket.assigns.values["conditional"])
    |> Map.put_new("origins", socket.assigns.values["origins"])
    |> Map.put_new("branding", socket.assigns.values["branding"])
    |> normalize_values()
  end

  # LiveView adds these markers to phx-change for fields the editor has not touched.
  defp without_unused(%{} = values) do
    Map.new(values, fn {key, value} -> {key, without_unused(value)} end)
    |> Map.reject(fn {key, _} -> String.starts_with?(key, "_unused_") end)
  end

  defp without_unused(value), do: value

  defp normalize_values(values) do
    consents =
      case values["consents"] do
        rows when is_map(rows) ->
          rows |> Enum.sort_by(fn {index, _} -> id(index) || 0 end) |> Enum.map(&elem(&1, 1))

        rows when is_list(rows) ->
          rows

        _ ->
          []
      end

    values
    |> Map.update("individual", scenario_values(%{}), &normalize_scenario_values/1)
    |> Map.put("consents", Enum.map(consents, &Map.put(&1, "required", checked?(&1["required"]))))
    |> Map.update("fields", %{}, fn fields ->
      Map.new(fields, fn {key, field} ->
        {key,
         %{"visible" => checked?(field["visible"]), "required" => checked?(field["required"])}}
      end)
    end)
    |> then(fn values ->
      Enum.reduce(
        ~w(branding call sms vk telegram email_login groups specific show_services show_team analytics_enabled metrica_enabled),
        values,
        fn key, acc ->
          Map.put(acc, key, checked?(acc[key]))
        end
      )
    end)
  end

  defp content(values, data, role) do
    scenario = values["scenario"]
    form_type = values["form_type"]

    service =
      Enum.find_value(data.services, fn {_, id} ->
        if to_string(id) == values["service"], do: id
      end)

    performer =
      Enum.find_value(data.performers, fn {_, id} ->
        if to_string(id) == values["performer"], do: id
      end)

    groups = data.groups && (scenario == "group_schedule" || values["groups"])
    paths = Enum.uniq([scenario] ++ if(groups, do: ["group_schedule"], else: []))
    previous = (data.page && data.page.content) || Publication.defaults()
    verified = values["mode"] == "verified"

    methods =
      values
      |> Map.take(~w(call sms vk telegram email_login))
      |> Map.put("contact_required", verified)

    available = Publication.available_login_methods(data.org.id, methods)

    individual =
      case scenario_settings(values["individual"]) do
        :invalid when form_type == "classic" -> previous["individual"]
        scenario -> scenario
      end

    conditional =
      values["conditional"]
      |> Map.update("max_dates", nil, &conditional_limit/1)
      |> Map.update("max_seats", nil, &conditional_limit/1)
      |> Map.update("show_phone", false, &checked?/1)
      |> Map.update("pass_shop_url", nil, fn
        value when value in [nil, ""] -> nil
        value -> String.trim(value)
      end)

    cond do
      form_type == "custom" && !ConditionalPaths.valid?(conditional) ->
        {:error, gettext("Проверьте вид записи, лимиты мест и дат и HTTPS-ссылку на витрину.")}

      individual == :invalid and form_type != "legacy" ->
        {:error,
         gettext(
           "Проверьте подписи шагов, координаты и целевые ссылки. У каждой ссылки нужен уникальный путь и хотя бы один предвыбор."
         )}

      form_type == "legacy" && scenario == "preselected" && is_nil(service) && is_nil(performer) ->
        {:error, gettext("Выберите услугу или специалиста для предвыбора.")}

      form_type == "legacy" && scenario == "group_schedule" && !data.groups ->
        {:error, gettext("Подключите групповые занятия для этого сценария.")}

      verified && Enum.all?(available, &(&1 in ~w(guest email))) ->
        {:error,
         gettext(
           "Для обязательного подтверждения включите доступный звонок, SMS, VK ID или Telegram Login."
         )}

      get_in(values, ["fields", "email", "visible"]) &&
        get_in(values, ["fields", "email", "required"]) &&
          !ClientLogin.configured?(data.org.id, "email") ->
        {:error, gettext("Чтобы запрашивать почту при записи, настройте отправку писем.")}

      (values["analytics_enabled"] ||
         (values["metrica_enabled"] && previous["metrica_enabled"] == false)) &&
          !Enum.any?(values["consents"], &(&1["purpose"] == "analytics" && !&1["required"])) ->
        {:error, gettext("Добавьте добровольное согласие, чтобы включить аналитику.")}

      Enum.any?(
        values["consents"],
        &(String.trim(&1["text"] || "") == "" || !valid_consent_url?(&1["url"]))
      ) ->
        {:error, gettext("Для каждого согласия нужен текст и, при наличии ссылки, HTTPS-адрес.")}

      true ->
        origins =
          if role == :operator,
            do: String.split(values["origins"] || "", ~r/\s+/, trim: true) |> Enum.uniq(),
            else: previous["origins"]

        booking = %{
          "service_id" => service,
          "performer_id" => performer,
          "specific" => values["specific"]
        }

        blocks = layout_blocks(previous["blocks"], booking, values, role, data)

        theme =
          Map.merge(
            previous["theme"],
            Map.take(
              values,
              ~w(name description contacts phone website email color button_color selection_color logo media background_color background_mode palette)
            )
          )

        {:ok,
         Map.merge(methods, %{
           "form_type" => if(form_type == "legacy", do: nil, else: form_type),
           "branch_ids" => form_ids(values["branch_ids"]),
           "locale" => values["locale"],
           "analytics_enabled" => values["analytics_enabled"],
           "metrica_enabled" => values["metrica_enabled"],
           "conditional" =>
             if(form_type == "custom", do: conditional, else: previous["conditional"]),
           "individual" =>
             if(form_type == "legacy" and !previous["individual"], do: nil, else: individual),
           "paths" => if(form_type == "custom", do: ["free_order"], else: paths),
           "theme" => theme,
           "blocks" => blocks,
           "fields" => contact_fields(values),
           "consents" => consents(values["consents"], previous["consents"]),
           "branding" =>
             if(role == :operator, do: values["branding"], else: previous["branding"]),
           "origins" => origins
         })}
    end
  end

  defp conditional_limit(value) when is_integer(value), do: value
  defp conditional_limit(value), do: id(value)

  defp step_position(order, _, %{"target" => target}), do: Enum.find_index(order, &(&1 == target))
  defp step_position(_, source, %{"direction" => "up"}), do: source - 1
  defp step_position(_, source, %{"direction" => "down"}), do: source + 1
  defp step_position(_, _, _), do: nil

  defp scenario_values(content) do
    case content["individual"] do
      %{} = scenario ->
        Map.update!(scenario, "links", fn links ->
          links |> Enum.sort() |> Enum.map(fn {key, link} -> Map.put(link, "key", key) end)
        end)

      _ ->
        defaults = Map.put(IndividualScenario.defaults(), "links", [])

        case List.first(content["paths"] || []) do
          "performer_first" ->
            Map.merge(defaults, %{"format" => "steps", "order" => ~w(performer service time)})

          "time_first" ->
            Map.merge(defaults, %{"format" => "steps", "order" => ~w(time service performer)})

          "service_first" when not is_map_key(content, "form_type") ->
            Map.put(defaults, "format", "steps")

          _ ->
            defaults
        end
    end
  end

  defp normalize_scenario_values(values) do
    values
    |> Map.update("links", [], fn
      links when is_map(links) ->
        links |> Enum.sort_by(fn {index, _} -> id(index) || 0 end) |> Enum.map(&elem(&1, 1))

      links when is_list(links) ->
        links
    end)
    |> Map.put("nearby", checked?(values["nearby"]))
  end

  defp scenario_settings(values) do
    links =
      Enum.map(values["links"], fn link ->
        attributes =
          for key <- ~w(branch_id service_id performer_id),
              value = id(link[key]),
              into: %{},
              do: {key, value}

        campaign = String.trim(link["campaign"] || "")

        attributes =
          if campaign == "", do: attributes, else: Map.put(attributes, "campaign", campaign)

        {String.trim(link["key"] || ""), Map.put(attributes, "mode", link["mode"])}
      end)

    locations =
      for {branch, %{"lat" => lat, "lon" => lon}} <- values["branch_locations"] || %{},
          lat not in ["", nil] or lon not in ["", nil],
          into: %{} do
        {branch, %{"lat" => coordinate(lat), "lon" => coordinate(lon)}}
      end

    normalized =
      values
      |> Map.put("links", Map.new(links))
      |> Map.put("branch_locations", locations)
      |> Map.put_new("branch_view", "list")
      |> Map.put("category_ids", form_ids(values["category_ids"]))
      |> Map.put("excluded_any_ids", form_ids(values["excluded_any_ids"]))
      |> Map.put(
        "excluded_any_by_branch",
        for(
          {branch, raw} <- values["excluded_any_by_branch"] || %{},
          ids = form_ids(raw),
          ids != [],
          into: %{},
          do: {branch, ids}
        )
      )
      |> Map.put("service_id", id(values["service_id"]))
      |> Map.put("performer_id", id(values["performer_id"]))

    if map_size(normalized["links"]) == length(links) and IndividualScenario.valid?(normalized),
      do: normalized,
      else: :invalid
  end

  defp coordinate(value) when is_number(value), do: value

  defp coordinate(value) when is_binary(value) do
    case Float.parse(String.replace(String.trim(value), ",", ".")) do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp coordinate(_), do: nil

  defp form_ids(values),
    do: values |> List.wrap() |> Enum.map(&id/1) |> Enum.reject(&is_nil/1) |> Enum.uniq()

  defp scenario_branch_options(branches) do
    [{gettext("Любой"), ""} | Enum.map(branches, &{&1.name, &1.id})]
  end

  defp block_scope(content, key) do
    case get_in(content, ["blocks", key, "ids"]) do
      ids when is_list(ids) -> Enum.map(ids, &to_string/1)
      _ -> []
    end
  end

  defp layout_blocks(previous, booking, values, :operator, data) do
    selections = [{"services", data.services}, {"team", data.performers}]

    Enum.reduce(selections, Map.put(previous, "booking", booking), fn {key, options}, blocks ->
      chosen =
        for {_, id} <- options,
            is_integer(id),
            to_string(id) in List.wrap(values[key <> "_scope"]),
            do: id

      if values["show_" <> key],
        do: Map.put(blocks, key, Map.put(Map.get(blocks, key, %{}), "ids", chosen)),
        else: Map.delete(blocks, key)
    end)
  end

  defp layout_blocks(previous, booking, _, _, _), do: Map.put(previous, "booking", booking)

  defp contact_fields(values) do
    for {key, _} <- localized_fields(),
        key in ~w(name phone) || get_in(values, ["fields", key, "visible"]) do
      %{
        "key" => key,
        "required" => key in ~w(name phone) || get_in(values, ["fields", key, "required"])
      }
    end
  end

  defp consents(rows, previous) do
    Enum.map(rows, fn row ->
      original = Enum.find(previous, &(&1["purpose"] == row["purpose"]))

      purpose =
        cond do
          original -> original["purpose"]
          row["purpose"] in ~w(analytics marketing) -> row["purpose"]
          true -> "agreement-" <> Workplace.random_token()
        end

      row = if purpose in ~w(analytics marketing), do: Map.put(row, "required", false), else: row
      current = Map.merge(Map.take(row, ~w(text url required)), %{"purpose" => purpose})

      version =
        if original && Map.take(original, Map.keys(current)) == current,
          do: original["version"],
          else: Workplace.random_token()

      Map.put(current, "version", version)
    end)
  end

  defp valid_consent_url?(url) when url in ["", nil], do: true
  defp valid_consent_url?(url), do: not is_nil(Publication.origin_of(url))

  defp checked?(value), do: value in [true, "true"]

  defp editor_tabs(:operator), do: localized_tabs()

  defp editor_tabs(_) do
    Enum.reject(localized_tabs(), &(elem(&1, 0) == "layout")) ++
      [{"address", gettext("Адрес и публикация")}]
  end

  defp tab(data, requested, role) do
    allowed =
      cond do
        data.editor && data.page -> Enum.map(editor_tabs(role), &elem(&1, 0))
        data.can_create && role == :staff -> ["address"]
        true -> ["links"]
      end

    if requested in allowed, do: requested, else: hd(allowed)
  end

  defp editor_path(role, data, tab) do
    base =
      if role == :operator,
        do: "/operator/organizations/#{data.org.id}/site/editor",
        else: path(data.org.id)

    query = %{tab: tab}
    query = if data.branch, do: Map.put(query, :branch, data.branch.id), else: query
    query = if data.form_id, do: Map.put(query, :form, data.form_id), else: query
    base <> "?" <> URI.encode_query(query)
  end

  defp link_options(catalog, key) do
    [
      {gettext("Любой"), ""}
      | catalog
        |> Enum.map(&Map.fetch!(&1, key))
        |> Enum.uniq_by(& &1.id)
        |> Enum.map(&{&1.name, &1.id})
    ]
  end

  defp link(url, params) when map_size(params) == 0, do: url
  defp link(url, params), do: url <> "?" <> URI.encode_query(params)

  defp parsed_origins(value) do
    (value || "")
    |> String.split(~r/\s+/, trim: true)
    |> Enum.map(&PublishedForm.normalize_origin/1)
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
