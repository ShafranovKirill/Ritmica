defmodule RitmicaWeb.PublicationLive do
  @moduledoc false
  use Phoenix.LiveView, log: false

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1]
  alias Ritmica.{Access, Catalog, ClientLogin, Organizations, Publication, Workplace}
  alias RitmicaWeb.PublicPage

  @scenarios [
    {"service_first", "Пошаговый", "Услуга, специалист, затем дата и время"},
    {"performer_first", "Сначала специалист", "Специалист, услуга, затем дата и время"},
    {"time_first", "Сначала дата", "Дата, услуга и специалист, затем свободное время"},
    {"preselected", "С предвыбором", "Услуга или специалист уже выбраны"},
    {"free_order", "Свободный порядок", "Посетитель сам выбирает порядок"},
    {"group_schedule", "Расписание групп", "Занятия и свободные места по датам"}
  ]
  @fields [{"name", "Имя"}, {"phone", "Телефон"}, {"email", "Email"}, {"comment", "Комментарий"}]
  @methods [
    {"call", "Звонок"},
    {"sms", "SMS"},
    {"vk", "VK ID"},
    {"telegram", "Telegram Login"},
    {"email_login", "Email"}
  ]
  @tabs [
    {"scenario", "Сценарий"},
    {"fields", "Поля и согласия"},
    {"login", "Способы входа"},
    {"theme", "Оформление"},
    {"layout", "Макет сайта"},
    {"links", "Ссылки и встраивание"},
    {"preview", "Предпросмотр"}
  ]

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
       scenarios: @scenarios,
       fields: @fields,
       methods: @methods,
       selection: %{},
       embed: "button"
     )
     |> allow_upload(:logo,
       accept: ~w(.png .jpg .jpeg .webp),
       max_file_size: 14_000,
       auto_upload: true
     )}
  end

  @impl true
  def handle_params(%{"org" => raw} = params, _, socket) do
    org = id(raw)

    socket =
      if socket.assigns[:org] == org do
        socket
      else
        socket =
          Enum.reduce(
            socket.assigns.uploads.logo.entries,
            socket,
            &cancel_upload(&2, :logo, &1.ref)
          )

        assign(socket, values: nil, revision: nil, selection: %{}, embed: "button", notice: nil)
      end

    {:noreply,
     socket
     |> assign(org: org, branch_id: id(params["branch"]), tab: params["tab"] || "scenario")
     |> refresh()}
  end

  @impl true
  def handle_info(:workplace_access_changed, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_event(event, params, socket) do
    socket = refresh(socket)
    {:noreply, if(socket.assigns.data, do: command(event, params, socket), else: socket)}
  end

  defp command("choose-link", params, %{assigns: %{data: %{published: %{url: _}}}} = socket) do
    selection =
      params
      |> Map.take(~w(branch_id service_id performer_id))
      |> Enum.reject(fn {_, value} -> value == "" end)
      |> Map.new()

    case Publication.selection(socket.assigns.org, socket.assigns.data.catalog, selection) do
      {:ok, _} ->
        embed =
          if params["embed"] in ~w(button modal inline groups),
            do: params["embed"],
            else: "button"

        assign(socket, selection: selection, embed: embed, notice: nil)

      _ ->
        assign(socket,
          selection: %{},
          notice: "Выбранная комбинация отсутствует в публичном каталоге."
        )
    end
  end

  defp command(event, params, %{assigns: %{data: %{editor: true}}} = socket) do
    edit(event, params, socket)
  end

  defp command(_, _, socket), do: socket

  defp edit("change", %{"settings" => values}, socket),
    do: assign(socket, values: submitted_values(socket, values), notice: nil)

  defp edit("add-consent", params, socket) do
    update(socket, :values, fn values ->
      rows = values["consents"]
      purpose = if params["purpose"] == "marketing", do: "marketing", else: nil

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

  defp edit("cancel-logo", %{"ref" => ref}, socket), do: cancel_upload(socket, :logo, ref)

  defp edit("remove-logo", _, socket),
    do: update(socket, :values, &Map.put(&1, "logo", nil))

  defp edit("ready", %{"revision" => raw}, socket) do
    %{data: data, actor: actor, org: org, values: values, revision: revision} = socket.assigns

    with true <-
           socket.assigns.live_action == :staff && data.org.id == org && data.page &&
             socket.assigns.tab == "preview" && revision == data.page.revision &&
             values == values(data) && socket.assigns.uploads.logo.entries == [],
         ^revision <- id(raw),
         {:ok, _} <- Publication.mark_ready(actor, org, revision) do
      socket |> refresh() |> assign(notice: "Черновик передан оператору.")
    else
      _ -> assign(socket, notice: "Сохраните актуальный черновик и откройте его предпросмотр.")
    end
  end

  defp edit("reload", _, socket),
    do: socket |> assign(values: nil, revision: nil, notice: nil) |> refresh()

  defp edit("save", %{"settings" => values}, socket) do
    data = socket.assigns.data
    {complete, pending} = uploaded_entries(socket, :logo)

    errors =
      upload_errors(socket.assigns.uploads.logo) ++
        Enum.flat_map(
          socket.assigns.uploads.logo.entries,
          &upload_errors(socket.assigns.uploads.logo, &1)
        )

    socket = assign(socket, values: submitted_values(socket, values))

    if pending == [] && errors == [] do
      images =
        if complete == [], do: [], else: consume_uploaded_entries(socket, :logo, &read_image/2)

      save(socket, data, images)
    else
      assign(socket, notice: "Завершите загрузку логотипа или удалите файл с ошибкой.")
    end
  end

  defp edit(_, _, socket), do: socket

  defp save(socket, _data, [:invalid]),
    do: assign(socket, notice: "Выберите файл PNG, JPEG или WebP.")

  defp save(socket, data, images) do
    values = socket.assigns.values
    values = Map.put(values, "logo", List.first(images) || values["logo"])
    socket = assign(socket, values: values)

    with {:ok, content} <- content(values, data, socket.assigns.live_action),
         {:ok, _} <-
           Publication.save_draft(
             socket.assigns.actor,
             data.org.id,
             content,
             socket.assigns.revision
           ) do
      socket |> assign(values: nil, revision: nil, notice: "Черновик сохранён.") |> refresh()
    else
      {:error, {:stale, _}} ->
        assign(socket,
          notice: "Черновик изменился. Сверьте данные и загрузите актуальную ревизию."
        )

      {:error, message} when is_binary(message) ->
        assign(socket, notice: message)

      _ ->
        assign(socket, notice: "Не удалось сохранить. Проверьте поля, адреса и объём черновика.")
    end
  end

  defp refresh(
         %{
           assigns: %{
             actor: actor,
             org: org,
             work_token: token,
             live_action: role,
             branch_id: branch_id
           }
         } = socket
       ) do
    case Workplace.authenticate(token, Atom.to_string(role)) do
      {:ok, %{account_id: ^actor}} ->
        case load(actor, org, role, branch_id) do
          {:ok, data} ->
            socket
            |> assign(:data, data)
            |> assign_new_values(data)

          _ ->
            assign(socket,
              data: nil,
              values: nil,
              revision: nil,
              notice: "Онлайн-запись недоступна."
            )
        end

      _ ->
        socket
        |> assign(data: nil, values: nil)
        |> redirect(to: if(role == :staff, do: "/admin/sign-in", else: "/operator/sign-in"))
    end
  rescue
    DBConnection.ConnectionError ->
      assign(socket, data: nil, notice: "Не удалось загрузить настройки. Повторите попытку.")
  end

  defp assign_new_values(%{assigns: %{values: nil}} = socket, data) do
    assign(socket, values: values(data), revision: if(data.page, do: data.page.revision, else: 0))
  end

  defp assign_new_values(socket, _), do: socket

  defp load(actor, org, role, branch_id) when is_integer(org) do
    with {:ok, organization} <- organization(actor, org, role),
         true <- enabled?(organization) do
      branches =
        if role == :staff, do: result(Organizations.list_branches(actor, org)) || [], else: []

      branch = Enum.find(branches, &(&1.id == branch_id)) || List.first(branches)
      editor = role == :operator || organization.role == :owner
      page = if editor, do: result(Publication.preview(actor, org))

      published =
        if organization.catalog_public do
          case Publication.current(org) do
            {:ok, version, content} ->
              %{
                version: version,
                content: content,
                url: Publication.permanent_url(organization.slug)
              }

            _ ->
              nil
          end
        end

      catalog =
        case published && Catalog.public_catalog(organization.slug) do
          {:ok, catalog} -> catalog.offerings
          _ -> []
        end

      preview = if editor, do: result(Publication.preview_catalog(actor, org))

      {:ok,
       %{
         org: organization,
         branches: branches,
         branch: branch,
         page: page,
         editor: editor,
         published: published,
         catalog: catalog,
         groups: :group_classes in organization.enabled_blocks,
         preview: preview,
         services: link_options((preview && preview.offerings) || [], :service),
         performers: link_options((preview && preview.offerings) || [], :performer)
       }}
    end
  end

  defp load(_, _, _, _), do: :error

  defp organization(actor, org, :operator), do: Organizations.get_for_operator(actor, org)

  defp organization(actor, org, :staff) do
    with {:ok, member} <- Access.authorize(actor, org, :member),
         {:ok, organization} <- Access.found(Ritmica.Repo.get(Organizations.Organization, org)) do
      {:ok, Map.put(organization, :role, member.role)}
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
        "scenario" =>
          Enum.find(paths, &(&1 in Enum.map(@scenarios, fn {key, _, _} -> key end))) ||
            "service_first",
        "groups" => data.groups && "group_schedule" in paths,
        "mode" => if(content["contact_required"], do: "verified", else: "guest"),
        "name" => theme["name"] || "",
        "description" => theme["description"] || "",
        "contacts" => theme["contacts"] || "",
        "show_services" => is_map(content["blocks"]["services"]),
        "show_team" => is_map(content["blocks"]["team"]),
        "services_scope" => block_scope(content, "services"),
        "team_scope" => block_scope(content, "team"),
        "color" => PublicPage.color(theme["color"]),
        "logo" => theme["logo"],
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
    |> Map.put("logo", socket.assigns.values["logo"])
    |> Map.put_new("origins", socket.assigns.values["origins"])
    |> Map.put_new("branding", socket.assigns.values["branding"])
    |> normalize_values()
  end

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
    |> Map.put("consents", Enum.map(consents, &Map.put(&1, "required", checked?(&1["required"]))))
    |> Map.update("fields", %{}, fn fields ->
      Map.new(fields, fn {key, field} ->
        {key,
         %{"visible" => checked?(field["visible"]), "required" => checked?(field["required"])}}
      end)
    end)
    |> then(fn values ->
      Enum.reduce(
        ~w(branding call sms vk telegram email_login groups specific show_services show_team),
        values,
        fn key, acc ->
          Map.put(acc, key, checked?(acc[key]))
        end
      )
    end)
  end

  defp content(values, data, role) do
    scenario = values["scenario"]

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

    cond do
      scenario == "preselected" && is_nil(service) && is_nil(performer) ->
        {:error, "Выберите услугу или специалиста для предвыбора."}

      scenario == "group_schedule" && !data.groups ->
        {:error, "Подключите групповые занятия для этого сценария."}

      verified && Enum.all?(available, &(&1 in ~w(guest email))) ->
        {:error,
         "Для обязательного подтверждения включите доступный звонок, SMS, VK ID или Telegram Login."}

      get_in(values, ["fields", "email", "visible"]) &&
        get_in(values, ["fields", "email", "required"]) &&
          !ClientLogin.configured?(data.org.id, "email") ->
        {:error, "Для обязательного email сначала настройте отправку писем."}

      Enum.any?(
        values["consents"],
        &(String.trim(&1["text"] || "") == "" || !valid_consent_url?(&1["url"]))
      ) ->
        {:error, "Для каждого согласия нужен текст и, при наличии ссылки, HTTPS-адрес."}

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
          Map.merge(previous["theme"], Map.take(values, ~w(name description contacts color logo)))

        {:ok,
         Map.merge(methods, %{
           "paths" => paths,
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
    for {key, _} <- @fields,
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
          row["purpose"] == "marketing" -> "marketing"
          true -> "agreement-" <> Workplace.random_token()
        end

      row = if purpose == "marketing", do: Map.put(row, "required", false), else: row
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

  defp read_image(%{path: path}, _) do
    case File.read(path) do
      {:ok, <<137, "PNG", 13, 10, 26, 10, _::binary>> = bytes} -> image("png", bytes)
      {:ok, <<255, 216, 255, _::binary>> = bytes} -> image("jpeg", bytes)
      {:ok, <<"RIFF", _::binary-size(4), "WEBP", _::binary>> = bytes} -> image("webp", bytes)
      _ -> {:ok, :invalid}
    end
  end

  defp image(type, bytes), do: {:ok, "data:image/#{type};base64," <> Base.encode64(bytes)}

  defp editor_tabs(:operator), do: @tabs
  defp editor_tabs(_), do: Enum.reject(@tabs, &(elem(&1, 0) == "layout"))

  defp tab(data, requested, role) do
    allowed = if data.editor, do: Enum.map(editor_tabs(role), &elem(&1, 0)), else: ["links"]
    if requested in allowed, do: requested, else: hd(allowed)
  end

  defp editor_path(:operator, data, tab),
    do: "/operator/organizations/#{data.org.id}/site/editor?tab=#{tab}"

  defp editor_path(:staff, data, tab) do
    query = if data.branch, do: %{branch: data.branch.id, tab: tab}, else: %{tab: tab}
    path(data.org.id) <> "?" <> URI.encode_query(query)
  end

  defp link_options(catalog, key) do
    [
      {"Любой", ""}
      | catalog
        |> Enum.map(&Map.fetch!(&1, key))
        |> Enum.uniq_by(& &1.id)
        |> Enum.map(&{&1.name, &1.id})
    ]
  end

  defp link(url, params) when map_size(params) == 0, do: url
  defp link(url, params), do: url <> "?" <> URI.encode_query(params)

  defp embed_code(url, "button"), do: ~s|<a href="#{escape(url)}">Записаться</a>|

  defp embed_code(url, mode) do
    separator = if String.contains?(url, "?"), do: "&", else: "?"
    source = escape(url <> separator <> "embed=" <> mode)
    frame = ~s|<iframe src="#{source}" title="Онлайн-запись" width="100%" height="720"></iframe>|
    fallback = ~s|<a href="#{escape(url)}">Открыть форму записи</a>|

    if mode == "modal" do
      ~s|<button type="button" onclick="this.nextElementSibling.showModal()">Записаться</button><dialog><form method="dialog"><button>Закрыть</button></form>#{frame}</dialog>#{fallback}|
    else
      frame <> fallback
    end
  end

  attr(:name, :string, required: true)
  attr(:label, :string, required: true)
  attr(:checked, :boolean, default: false)
  attr(:locked, :boolean, default: false)
  attr(:silent, :boolean, default: false)

  defp toggle(assigns) do
    ~H"""
    <label class="publication-toggle">
      <input type="hidden" name={@name} value={if @locked, do: "true", else: "false"} />
      <input type="checkbox" role="switch" name={@name} value="true" checked={@checked} disabled={@locked} aria-label={@label} />
      <span :if={!@silent}>{@label}</span>
    </label>
    """
  end

  defp upload_message(:too_large), do: "Файл больше 14 КБ."
  defp upload_message(_), do: "Выберите один файл PNG, JPEG или WebP."

  defp escape(value), do: value |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
