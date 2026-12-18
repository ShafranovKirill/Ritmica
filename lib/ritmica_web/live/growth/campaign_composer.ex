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

  @impl true
  def mount(socket),
    do: {:ok, assign(socket, preview: nil, draft: %{}, error: nil, channels: @channels)}

  @impl true
  def render(assigns) do
    ~H"""
    <div class="admin-stack">
      <p :if={@error} class="work-alert" role="alert">{@error}</p>
      <p :if={@segments == []} class="work-empty">{gettext("Сначала сохраните сегмент.")}</p>
      <form :if={@segments != [] && !@preview} id="growth-campaign" phx-submit="preview" phx-target={@myself} class="admin-stack">
        <.field name="segment" label={gettext("Сегмент")} type="select" value={@draft["segment"]} options={[{gettext("Выберите сегмент"), ""} | options(@segments)]} required />
        <.field name="channel" label={gettext("Канал")} type="select" value={@draft["channel"] || "sms"} options={@channels} required />
        <.field name="body" label={gettext("Сообщение")} type="textarea" value={@draft["body"]} maxlength="500" required />
        <SaladUI.Button.button class="work-button work-primary">{gettext("Проверить аудиторию")}</SaladUI.Button.button>
      </form>
      <SaladUI.Card.card :if={@preview} class="work-card admin-card admin-stack" id="growth-preview">
        <h3>{gettext("Предпросмотр рассылки")}</h3>
        <p class="work-hint">{label(options(@segments), @preview.segment)} {label(@channels, @preview.channel)}</p>
        <p class="growth-message">{@preview.body}</p>
        <dl class="growth-metrics">
          <div><dt>{gettext("К отправке")}</dt><dd>{Map.get(@preview.counts, nil, 0)}</dd></div>
          <div><dt>{gettext("Нет согласия на маркетинг")}</dt><dd>{Map.get(@preview.counts, "consent", 0)}</dd></div>
          <div><dt>{gettext("Нет доступного адресата")}</dt><dd>{Map.get(@preview.counts, "destination", 0)}</dd></div>
        </dl>
        <p :if={!@preview.enabled} class="work-alert" role="status">{message(@preview.channel_error)}</p>
        <p :if={length(@preview.rows) > 1000} class="work-alert" role="status">{gettext("В сегменте больше 1000 клиентов. Уточните условия отбора.")}</p>
        <div class="admin-actions">
          <SaladUI.Button.button :if={@preview.enabled && length(@preview.rows) <= 1000} type="button" id="growth-launch" phx-click="launch" phx-target={@myself}
            class="work-button work-primary" phx-disable-with={gettext("Запускаем…")}>
            {gettext("Запустить для")} {Map.get(@preview.counts, nil, 0)}
          </SaladUI.Button.button>
          <SaladUI.Button.button type="button" phx-click="edit-campaign" phx-target={@myself} class="work-button work-outline">{gettext("Изменить")}</SaladUI.Button.button>
        </div>
      </SaladUI.Card.card>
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

  defp edit("preview", values, socket) do
    socket = assign(socket, draft: values, preview: nil)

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
         %{assigns: %{preview: %{enabled: true} = preview}} = socket
       ) do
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
              %{
                "campaign" => campaign
              }
            )
        )

      {:error, reason} ->
        socket |> assign(preview: nil) |> fail(reason)
    end
  end

  defp edit(_, _, socket), do: socket
  defp fail(socket, reason), do: assign(socket, error: message(reason))
end
