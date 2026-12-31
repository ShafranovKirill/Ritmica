defmodule RitmicaWeb.GrowthLive.CampaignComposer do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1]
  import RitmicaWeb.GrowthLive.Fields, only: [label: 2, message: 1]
  alias Ritmica.{Campaigns}

  @channels [{"SMS", "sms"}, {"Push", "push"}]

  def channels, do: @channels
  def channel("sms"), do: :sms
  def channel("push"), do: :push
  def channel(_), do: nil

  alias RitmicaWeb.GrowthLive.{SectionData, SegmentForm}
  alias RitmicaWeb.GrowthNavigation

  def identity(data, key, params),
    do: "campaign-#{data.org.id}-#{data.branch && data.branch.id}-#{key}-#{id(params["segment"])}"

  def return_path(saved, segment \\ nil) do
    query = Map.merge(saved.query, %{"op" => saved.key, "new" => "1"})
    query = if segment, do: Map.put(query, "segment", segment), else: query
    GrowthNavigation.path(saved.org, :campaigns, saved.branch, query)
  end

  @impl true
  def update(%{close: true}, socket) do
    if socket.assigns.dirty do
      {:ok, assign(socket, leaving: !socket.assigns.leaving)}
    else
      {:ok, close(socket)}
    end
  end

  def update(attrs, socket) do
    draft = if attrs.initial, do: attrs.initial.draft, else: %{}

    draft =
      if attrs.params["segment"],
        do: Map.put(draft, "segment", attrs.params["segment"]),
        else: draft

    {:ok,
     socket
     |> assign(attrs)
     |> assign_new(:draft, fn -> draft end)
     |> assign_new(:dirty, fn -> attrs.initial != nil end)
     |> assign_new(:leaving, fn -> false end)
     |> assign_new(:templates, fn -> false end)
     |> assign_new(:preview, fn -> nil end)
     |> assign_new(:error, fn -> nil end)
     |> assign(channels: @channels)}
  end

  defp close(%{assigns: a} = socket) do
    to =
      if source = id(a.params["from_segment"]) do
        query = Map.put(Map.take(a.params, ~w(name sort after page_ref)), "segment", source)
        GrowthNavigation.path(a.org, :segments, a.branch, query)
      else
        GrowthNavigation.path(a.org, :campaigns, a.branch, Map.take(a.params, ~w(page)))
      end

    push_patch(socket, to: to, replace: true)
  end

  defp eligible(p), do: Map.get(p.counts, nil, 0)
  defp launchable?(p), do: p.enabled && length(p.rows) <= 1000 && eligible(p) > 0

  @impl true
  def render(assigns) do
    ~H"""
    <div class="notification-drawer-layout">
      <header class="notification-drawer-heading">
        <h2 tabindex="-1" id="campaign-title">{gettext("Новая кампания")}</h2>
      </header>
      <div class="notification-drawer-content">
      <%= if @leaving do %>
        <h3 id="campaign-leave" tabindex="-1" phx-mounted={Phoenix.LiveView.JS.focus()}>{gettext("Отбросить изменения?")}</h3>
        <p>{gettext("Текст и выбранные условия не сохранятся. Кампания не запустится.")}</p>
        <div class="admin-actions">
          <RitmicaWeb.WorkplaceControls.button type="button" variant="primary" phx-click="continue" phx-target={@myself}>{gettext("Продолжить")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-click="discard" phx-target={@myself}>{gettext("Отбросить")}</RitmicaWeb.WorkplaceControls.button>
        </div>
      <% else %>
      <RitmicaWeb.WorkplaceControls.alert :if={@error} id="campaign-error" tabindex="-1" phx-mounted={Phoenix.LiveView.JS.focus()}>{@error}</RitmicaWeb.WorkplaceControls.alert>
      <%= if @segments == [] do %>
        <h3>{gettext("Кому отправить сообщение?")}</h3>
        <p class="work-hint">{gettext("Сохраните условия отбора клиентов. Сегмент появится здесь автоматически.")}</p>
        <div class="admin-actions">
          <RitmicaWeb.WorkplaceControls.button type="button" variant="primary" phx-click="templates" phx-target={@myself}>{gettext("Выбрать шаблон")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-click="segment" phx-target={@myself}>{gettext("Создать сегмент")}</RitmicaWeb.WorkplaceControls.button>
        </div>
        <div :if={@templates} class="admin-stack">
          <RitmicaWeb.WorkplaceControls.button :for={item <- SectionData.templates(@data.org)} type="button" variant="outline"
            phx-click="segment" phx-value-id={item.id} phx-target={@myself}>{item.name}</RitmicaWeb.WorkplaceControls.button>
        </div>
      <% end %>
      <form :if={@segments != [] && !@preview} id="growth-campaign" phx-change="draft" phx-submit="preview" phx-target={@myself} class="admin-stack">
        <.field name="segment" label={gettext("Сегмент")} type="select" value={@draft["segment"]} options={[{gettext("Выберите сегмент"), ""} | options(@segments)]} required />
        <%= if selected = Enum.find(@segments, &(to_string(&1.id) == @draft["segment"])) do %>
          <ul class="work-hint"><li :for={condition <- SegmentForm.summary(SegmentForm.segment_fields(selected.criteria), @data, GrowthNavigation.stages())}>{condition}</li></ul>
        <% end %>
        <.field name="channel" label={gettext("Канал")} type="select" value={@draft["channel"] || "sms"} options={@channels} required />
        <.field name="body" label={gettext("Сообщение")} type="textarea" value={@draft["body"]} maxlength="500" required />
        <p class="work-hint">{String.length(@draft["body"] || "")} / 500</p>
      </form>
      <SaladUI.Card.card :if={@preview} class="work-card admin-card admin-stack" id="growth-preview">
        <h3>{gettext("Предпросмотр рассылки")}</h3>
        <p class="work-hint">{label(options(@segments), @preview.segment)} {label(@channels, @preview.channel)}</p>
        <p class="growth-message">{@preview.body}</p>
        <dl class="growth-metrics">
          <div><dt>{gettext("Проверено")}</dt><dd>{length(@preview.rows)}</dd></div>
          <div><dt>{gettext("К отправке")}</dt><dd>{Map.get(@preview.counts, nil, 0)}</dd></div>
          <div><dt>{gettext("Нет согласия на маркетинг")}</dt><dd>{Map.get(@preview.counts, "consent", 0)}</dd></div>
          <div><dt>{gettext("Нет доступного адресата")}</dt><dd>{Map.get(@preview.counts, "destination", 0)}</dd></div>
        </dl>
        <RitmicaWeb.WorkplaceControls.alert :if={!@preview.enabled} kind="status">{message(@preview.channel_error)}</RitmicaWeb.WorkplaceControls.alert>
        <RitmicaWeb.WorkplaceControls.alert :if={length(@preview.rows) > 1000} kind="status">{gettext("В сегменте больше 1000 клиентов. Уточните условия отбора.")}</RitmicaWeb.WorkplaceControls.alert>
        <p :if={eligible(@preview) == 0} role="status" class="ritmica-empty-inline">{if @preview.rows == [], do: gettext("В сегменте нет клиентов."), else: gettext("Все получатели исключены.")}</p>
        <RitmicaWeb.WorkplaceControls.button :if={!@preview.enabled} type="button" variant="outline" phx-click="settings" phx-target={@myself}>{gettext("Настроить канал")}</RitmicaWeb.WorkplaceControls.button>
        <RitmicaWeb.WorkplaceControls.button :if={eligible(@preview) == 0 || length(@preview.rows) > 1000} type="button" variant="outline" phx-click="segment" phx-value-id={@preview.segment} phx-target={@myself}>{gettext("Изменить условия")}</RitmicaWeb.WorkplaceControls.button>
      </SaladUI.Card.card>
      <% end %>
      </div>
      <footer :if={!@leaving && @segments != []} class="notification-drawer-actions admin-actions">
          <RitmicaWeb.WorkplaceControls.button :if={!@preview} type="submit" form="growth-campaign" variant="primary">{gettext("Проверить аудиторию")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.button :if={@preview && launchable?(@preview)} type="button" id="growth-launch" phx-click="launch" phx-target={@myself}
            variant="primary" phx-disable-with={gettext("Запускаем…")}>
            {gettext("Запустить для")} {Map.get(@preview.counts, nil, 0)}
          </RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.button type="button" :if={@preview} phx-click="edit-campaign" phx-target={@myself} variant="outline">{gettext("Изменить")}</RitmicaWeb.WorkplaceControls.button>
      </footer>
    </div>
    """
  end

  @impl true
  def handle_event(event, params, %{assigns: %{actor: actor, work_token: token}} = socket) do
    case RitmicaWeb.WorkplaceAuth.current(token, "staff", actor) do
      {:ok, _} ->
        {:noreply, edit(event, Map.filter(params, fn {_, value} -> is_binary(value) end), socket)}

      _ ->
        {:noreply, RitmicaWeb.WorkplaceAuth.expired(socket)}
    end
  end

  defp edit("continue", _, socket), do: assign(socket, leaving: false)
  defp edit("discard", _, socket), do: close(socket)
  defp edit("templates", _, socket), do: assign(socket, templates: !socket.assigns.templates)

  defp edit("draft", values, socket),
    do:
      assign(socket,
        draft: Map.take(values, ~w(segment channel body)),
        preview: nil,
        dirty: true,
        error: nil
      )

  defp edit(action, values, %{assigns: a} = socket) when action in ["settings", "segment"] do
    saved = %{
      org: a.org,
      branch: a.branch,
      key: a.key,
      draft: a.draft,
      query: Map.take(a.params, ~w(page from_segment name sort after page_ref))
    }

    to =
      if action == "settings" do
        RitmicaWeb.StudioPaths.path(a.org, "campaigns", a.branch, %{"op" => a.key})
      else
        query =
          if values["id"],
            do: %{"new" => "edit", "segment" => values["id"]},
            else: %{"new" => "1"}

        GrowthNavigation.path(a.org, :segments, a.branch, Map.put(query, "op", a.key))
      end

    send(self(), {:campaign_detour, saved, to})
    assign(socket, preview: nil)
  end

  defp edit("preview", values, socket) do
    socket =
      assign(socket, draft: Map.take(values, ~w(segment channel body)), dirty: true, preview: nil)

    with segment when is_integer(segment) <- id(values["segment"]),
         channel when channel in [:sms, :push] <- channel(values["channel"]),
         body when is_binary(body) <- values["body"],
         {:ok, preview} <-
           Campaigns.preview(socket.assigns.actor, socket.assigns.org, segment, channel, body) do
      assign(socket,
        preview: Map.merge(preview, %{segment: segment, channel: channel, body: body}),
        error: nil
      )
    else
      {:error, reason} -> fail(socket, reason)
      _ -> fail(socket, :invalid_input)
    end
  end

  defp edit("edit-campaign", _, socket),
    do: assign(socket, preview: nil, error: nil)

  defp edit(
         "launch",
         _,
         %{
           assigns: %{
             preview: %{enabled: true, counts: %{nil => n}, rows: rows} = preview,
             leaving: false
           }
         } = socket
       )
       when n > 0 and length(rows) <= 1000 do
    case Campaigns.start(
           socket.assigns.actor,
           socket.assigns.org,
           socket.assigns.key,
           preview.segment,
           preview.channel,
           preview.body,
           preview.fingerprint
         ) do
      {:ok, campaign} ->
        push_patch(socket,
          to:
            RitmicaWeb.GrowthNavigation.path(
              socket.assigns.org,
              :campaigns,
              socket.assigns.branch,
              Map.put(Map.take(socket.assigns.params, ~w(page)), "campaign", campaign)
            )
        )

      {:error, reason} ->
        socket |> assign(preview: nil) |> fail(reason)
    end
  end

  defp edit(_, _, socket), do: socket
  defp fail(socket, reason), do: assign(socket, error: message(reason))
end
