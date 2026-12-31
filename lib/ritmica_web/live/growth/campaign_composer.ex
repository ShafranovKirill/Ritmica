defmodule RitmicaWeb.GrowthLive.CampaignComposer do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.LiveComponent

  import RitmicaWeb.AdminFields, only: [field: 1, id: 1, options: 1]
  import RitmicaWeb.GrowthLive.Fields, only: [label: 2, message: 1, skip_reason: 1]
  alias Ritmica.{Campaigns}

  @channels [{"SMS", "sms"}, {"Push", "push"}]

  def scenarios do
    [
      {gettext("Разовая рассылка"), ""},
      {gettext("За 3 дня до окончания абонемента"), "expiry"},
      {gettext("Возврат после 30 дней"), "return"},
      {gettext("День рождения"), "birthday"},
      {gettext("После первого визита"), "first"}
    ]
  end

  def hint("expiry"),
    do: gettext("За три календарных дня до окончания абонемента с доступными посещениями.")

  def hint("return"),
    do: gettext("На 31-й день после последнего визита, если нет текущей или будущей записи.")

  def hint("birthday"),
    do:
      gettext(
        "В дату рождения из карточки. Без даты сообщение не отправим. 29 февраля — только в високосный год."
      )

  def hint("first"),
    do: gettext("На следующий день после первого засчитанного визита, если он пока единственный.")

  def hint(_),
    do:
      gettext(
        "Проверим состав по текущим условиям сегмента. Отправка только после подтверждения."
      )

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
        query =
          Map.put(
            Map.take(a.params, ~w(current name member_status sort after page_ref)),
            "segment",
            source
          )

        GrowthNavigation.path(a.org, :segments, a.branch, query)
      else
        GrowthNavigation.path(a.org, :campaigns, a.branch, Map.take(a.params, ~w(page)))
      end

    send(self(), {:campaign_closed, a.id, to})
    socket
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
        <.field name="scenario" label={gettext("Когда отправлять")} type="select" value={@draft["scenario"] || ""} options={scenarios()} />
        <p class="work-hint">{hint(@draft["scenario"])}</p>
        <p class="work-hint" :if={@draft["scenario"] not in [nil,""]}>{gettext("Проверка ежедневно в 10:00 МСК. Сохраните сценарий и отдельно включите его в списке.")}</p>
        <.field name="segment" label={gettext("Сегмент")} type="select" value={@draft["segment"]} options={[{gettext("Выберите сегмент"), ""} | options(@segments)]} required />
        <%= if selected = Enum.find(@segments, &(to_string(&1.id) == @draft["segment"])) do %>
          <ul class="work-hint"><li :for={condition <- SegmentForm.summary(SegmentForm.segment_fields(selected.criteria), @data, GrowthNavigation.stages())}>{condition}</li></ul>
        <% end %>
        <.field name="channel" label={gettext("Канал")} type="select" value={@draft["channel"] || "sms"} options={@channels} required />
        <% setting = @data.campaign_channels[channel(@draft["channel"] || "sms")] %>
        <p class="work-hint" :if={setting}>{cond do
          !setting.allowed? -> gettext("Канал отключён. Проверить аудиторию можно без отправки.")
          !setting.ready? -> gettext("Канал не подключён. Доступен только предпросмотр.")
          true -> gettext("Канал готов. Учитываем только согласие на маркетинг.")
        end}</p>
        <.field name="body" label={gettext("Сообщение")} type="textarea" value={@draft["body"]} maxlength="500" required />
        <p class="work-hint">{String.length(@draft["body"] || "")} / 500</p>
      </form>
      <SaladUI.Card.card :if={@preview} class="work-card admin-card admin-stack" id="growth-preview">
        <h3>{gettext("Предпросмотр рассылки")}</h3>
        <p class="work-hint">{label(options(@segments), @preview.segment)} {label(@channels, @preview.channel)}</p>
        <p :if={@preview.scenario} class="work-hint">{hint(@preview.scenario)} {gettext("Показана выборка на сегодня. При запуске она будет пересчитана.")}</p>
        <p class="work-hint">{Enum.join(SegmentForm.summary(SegmentForm.segment_fields(@preview.criteria), @data, GrowthNavigation.stages())," · ")}</p>
        <p class="growth-message">{@preview.body}</p>
        <dl class="growth-metrics">
          <div><dt>{gettext("Проверено")}</dt><dd>{length(@preview.rows)}</dd></div>
          <div><dt>{gettext("К отправке")}</dt><dd>{Map.get(@preview.counts, nil, 0)}</dd></div>
          <div><dt>{gettext("Нет согласия на маркетинг")}</dt><dd>{Map.get(@preview.counts, "consent", 0)}</dd></div>
          <div><dt>{gettext("Нет доступного адресата")}</dt><dd>{Map.get(@preview.counts, "destination", 0)}</dd></div>
        </dl>
        <p :if={@preview.counts["duplicate"]} class="work-hint">{gettext("Повторные адресаты")} · {@preview.counts["duplicate"]}</p>
        <RitmicaWeb.WorkplaceControls.alert :if={!@preview.enabled} kind="status">{message(@preview.channel_error)}</RitmicaWeb.WorkplaceControls.alert>
        <RitmicaWeb.WorkplaceControls.alert :if={length(@preview.rows) > 1000} kind="status">{gettext("В сегменте больше 1000 клиентов. Уточните условия отбора.")}</RitmicaWeb.WorkplaceControls.alert>
        <p :if={eligible(@preview) == 0} role="status" class="ritmica-empty-inline">{if @preview.rows == [], do: if(@preview.scenario,do: gettext("Сегодня нет клиентов для этого события."),else: gettext("В сегменте нет клиентов.")), else: gettext("Все получатели исключены.")}</p>
        <RitmicaWeb.WorkplaceControls.button :if={!@preview.enabled} type="button" variant="outline" phx-click="settings" phx-target={@myself}>{gettext("Настроить канал")}</RitmicaWeb.WorkplaceControls.button>
        <RitmicaWeb.WorkplaceControls.button :if={eligible(@preview) == 0 || length(@preview.rows) > 1000} type="button" variant="outline" phx-click="segment" phx-value-id={@preview.segment} phx-target={@myself}>{gettext("Изменить условия")}</RitmicaWeb.WorkplaceControls.button>
        <div :if={@preview.people != []} id="campaign-audience" class="admin-stack">
          <h3>{gettext("Получатели и исключения")}</h3>
          <RitmicaWeb.DataTable.table rows={Enum.slice(@preview.people,@offset,10)}>
            <:col :let={person} label={gettext("Клиент")}>
              <strong>{person.name}</strong>
              <p class="work-hint">{label(options(@data.branches),person.branch_id)} · {if person.category_id,do: label(options(@data.categories),person.category_id),else: gettext("Без категории")}</p>
              <p class="work-hint">{GrowthNavigation.lifecycle_label(person.lifecycle)}</p>
            </:col>
            <:col :let={person} label={gettext("Решение")}>{if person.reason,do: skip_reason(person.reason),else: gettext("Подходит")}</:col>
          </RitmicaWeb.DataTable.table>
          <div class="admin-actions" :if={length(@preview.rows)>10}>
            <RitmicaWeb.WorkplaceControls.button type="button" phx-target={@myself} variant="outline" phx-click="previous" disabled={@offset == 0}>{gettext("Назад")}</RitmicaWeb.WorkplaceControls.button>
            <span>{@offset+1}–{min(@offset+10,length(@preview.rows))} / {length(@preview.rows)}</span>
            <RitmicaWeb.WorkplaceControls.button type="button" phx-target={@myself} variant="outline" phx-click="next" disabled={@offset+10 >= length(@preview.rows)}>{gettext("Далее")}</RitmicaWeb.WorkplaceControls.button>
          </div>
        </div>
      </SaladUI.Card.card>
      <% end %>
      </div>
      <footer :if={!@leaving && @segments != []} class="notification-drawer-actions admin-actions">
          <RitmicaWeb.WorkplaceControls.button :if={!@preview} type="submit" form="growth-campaign" variant="primary">{gettext("Проверить аудиторию")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.button :if={@preview && @preview.scenario && length(@preview.rows) <= 1000} type="button" variant="primary" phx-click="save-rule" phx-target={@myself} phx-disable-with={gettext("Сохраняем…")}>{gettext("Сохранить выключенным")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.button :if={@preview && !@preview.scenario && launchable?(@preview)} type="button" id="growth-launch" phx-click="launch" phx-target={@myself}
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
        draft: Map.take(values, ~w(segment channel body scenario)),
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
      query:
        Map.take(a.params, ~w(page from_segment current name member_status sort after page_ref))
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
      assign(socket,
        draft: Map.take(values, ~w(segment channel body scenario)),
        dirty: true,
        preview: nil
      )

    scenario = if values["scenario"] not in [nil, ""], do: values["scenario"]

    with segment when is_integer(segment) <- id(values["segment"]),
         channel when channel in [:sms, :push] <- channel(values["channel"]),
         body when is_binary(body) <- values["body"],
         {:ok, preview} <-
           Campaigns.preview(
             socket.assigns.actor,
             socket.assigns.org,
             segment,
             channel,
             body,
             scenario
           ) do
      assign(socket,
        offset: 0,
        preview: Map.merge(preview, %{segment: segment, channel: channel, body: body}),
        error: nil
      )
    else
      {:error, reason} -> fail(socket, reason)
      _ -> fail(socket, :invalid_input)
    end
  end

  defp edit(direction, _, %{assigns: %{preview: %{people: people}, offset: offset}} = socket)
       when direction in ["previous", "next"] do
    target = if direction == "next", do: offset + 10, else: offset - 10
    if target >= 0 and target < length(people), do: assign(socket, offset: target), else: socket
  end

  defp edit(
         "save-rule",
         _,
         %{assigns: %{preview: %{scenario: scenario} = p, leaving: false} = a} = socket
       )
       when is_binary(scenario) do
    case Campaigns.save_rule(
           a.actor,
           a.org,
           a.key,
           p.segment,
           scenario,
           p.channel,
           p.body,
           p.fingerprint
         ) do
      {:ok, _} ->
        socket
        |> put_flash(:info, gettext("Сценарий сохранён и выключен."))
        |> push_patch(to: GrowthNavigation.path(a.org, :campaigns, a.branch))

      {:error, reason} ->
        socket |> assign(preview: nil) |> fail(reason)
    end
  end

  defp edit("edit-campaign", _, socket),
    do: assign(socket, preview: nil, error: nil)

  defp edit(
         "launch",
         _,
         %{
           assigns: %{
             preview: %{scenario: nil, enabled: true, counts: %{nil => n}, rows: rows} = preview,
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
