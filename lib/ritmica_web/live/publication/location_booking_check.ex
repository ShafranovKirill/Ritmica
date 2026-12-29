defmodule RitmicaWeb.LocationBookingCheck do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias Ritmica.Permissions

  alias RitmicaWeb.{
    AdminFields,
    FinanceNavigation,
    NetworkWorkspace,
    StudioNavigation,
    WorkplaceControls
  }

  def status(%{reason: :block_disabled}, _), do: :disabled
  def status(%{status: :review}, _), do: :review
  def status(%{reason: :catalog_closed}, _), do: :catalog_closed
  def status(%{reason: reason}, _) when not is_nil(reason), do: :address
  def status(%{url: nil}, _), do: :address
  def status(%{new: true}, _), do: :address
  def status(%{visible: false}, _), do: :hidden
  def status(_, %{result: {:ok, %{payment: :unverified}}}), do: :unverified
  def status(_, %{result: {:ok, _}}), do: :ready
  def status(_, %{result: {:error, :no_pair}}), do: :no_pair
  def status(_, %{result: {:error, :no_time}}), do: :no_time
  def status(_, %{result: {:error, _}}), do: :failed
  def status(%{empty: true}, nil), do: :no_pair
  def status(_, _), do: :unchecked

  def can_check?(page), do: status(page, nil) in [:unchecked, :no_pair]

  def start(branch, options, params) do
    today = local_today(branch)
    service = unique_id(options, :service_id)

    %{
      id: System.unique_integer([:positive]),
      open: true,
      options: options,
      selection:
        selection(options, %{
          "service" => params["booking_service"] || to_string(service),
          "performer" => params["booking_performer"],
          "day" => date_value(params["booking_day"], today)
        }),
      task: nil,
      result: if(options == [], do: {:error, :no_pair}),
      checked_at: nil,
      date_error: nil
    }
  end

  def selection(options, params) do
    id = AdminFields.id(params["service"])
    matches = Enum.filter(options, &(&1.service_id == id))
    individual = AdminFields.id(params["performer"])

    performer =
      if Enum.any?(matches, &(&1.performer_id == individual)),
        do: individual,
        else: unique_id(matches, :performer_id)

    day = params["day"]
    day = if is_binary(day) && byte_size(day) <= 10, do: day, else: ""
    %{service: if(matches != [], do: id), performer: performer, day: day}
  end

  def pair(check) do
    %{service: service, performer: performer} = check.selection
    Enum.find(check.options, &(&1.service_id == service && &1.performer_id == performer))
  end

  def local_today(branch),
    do: DateTime.utc_now() |> DateTime.shift_zone!(branch.time_zone) |> DateTime.to_date()

  defp unique_id(options, key) do
    case options |> Enum.map(&Map.fetch!(&1, key)) |> Enum.uniq() do
      [one] -> one
      _ -> nil
    end
  end

  defp date_value(raw, fallback) when is_binary(raw) and byte_size(raw) == 10 do
    case Date.from_iso8601(raw) do
      {:ok, day} -> Date.to_iso8601(day)
      _ -> Date.to_iso8601(fallback)
    end
  end

  defp date_value(_, fallback), do: Date.to_iso8601(fallback)

  attr(:page, :map, required: true)
  attr(:org, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:check, :any, required: true)
  attr(:viewer, :boolean, required: true)
  attr(:editor, :boolean, required: true)

  def summary(assigns) do
    assigns = assign(assigns, state: status(assigns.page, assigns.check))

    ~H"""
    <SaladUI.Card.card id="booking-readiness" class="work-card admin-card booking-readiness">
      <div class="booking-readiness-copy" data-booking-state={@state}>
        <p class="work-hint booking-readiness-scope"><span>{@branch.name}</span></p>
        <div id="booking-readiness-result" aria-live="polite">
          <h2 tabindex="-1" id="booking-readiness-title">{title(@state)}</h2>
          <.explanation state={@state} check={@check} show_performer={@org.mode != :master} />
        </div>
      </div>
      <div :if={@state in [:unchecked, :ready, :no_time, :unverified, :failed, :no_pair] || (@editor && @state == :hidden)} class="admin-actions booking-readiness-actions">
        <.trigger :if={can_check?(@page)} checked={!!(@check && @check.result)} />
        <a :if={@editor && @state == :hidden} href="#location-visible" class="work-inline-link">{gettext("Настроить видимость")}</a>
        <.link :if={@state == :unverified && payment_path(@org, @branch)} navigate={payment_path(@org, @branch)} class="work-inline-link">{gettext("Настройки предоплаты")}</.link>
        <.repair_links :if={@state == :no_pair && (!@check || !@check.open)} org={@org} branch={@branch} check={@check} viewer={@viewer} />
      </div>
    </SaladUI.Card.card>
    """
  end

  attr(:checked, :boolean, default: false)

  def trigger(assigns) do
    ~H"""
    <RitmicaWeb.WorkplaceControls.button
      id="booking-check-trigger"
      type="button"
      variant="outline"
      phx-click="open-booking-check"
      aria-haspopup="dialog"
    >
      {if @checked, do: gettext("Открыть проверку"), else: gettext("Проверить время")}
    </RitmicaWeb.WorkplaceControls.button>
    """
  end

  defp title(:disabled), do: gettext("Онлайн-запись отключена для компании")
  defp title(:review), do: gettext("Требуется сверить прежние настройки")
  defp title(:catalog_closed), do: gettext("Публичный каталог компании закрыт")
  defp title(:address), do: gettext("Ссылка пока недоступна")
  defp title(:hidden), do: gettext("Страницу можно открыть, записаться нельзя")
  defp title(:no_pair), do: gettext("Нет услуг с доступным исполнителем")
  defp title(:no_time), do: gettext("На эту дату времени нет")
  defp title(:failed), do: gettext("Не удалось проверить время")
  defp title(:ready), do: gettext("Запись доступна")
  defp title(:unverified), do: gettext("Время найдено, условия оплаты не подтверждены")
  defp title(:unchecked), do: gettext("Время ещё не проверено")

  defp explanation(assigns) do
    ~H"""
    <p :if={@state in [:disabled, :review, :catalog_closed, :address, :hidden, :unchecked, :failed, :no_pair, :no_time]} class="work-hint booking-readiness-detail">
      {case @state do
        :disabled -> gettext("Уточните доступность модуля у администратора платформы.")
        :review -> gettext("Прежние публикации сохранены. Для продолжения нужно проверить настройки этой локации.")
        :catalog_closed -> gettext("Открытие каталога для клиентов проверяет администратор платформы.")
        :address ->
          if Ritmica.SiteAddresses.local?(),
            do: gettext("В режиме разработки локальная ссылка доступна после публикации страницы."),
            else: gettext("Платформа проверяет поддомен и публичный адрес локации. Если доступен предпросмотр, страницу можно увидеть в редакторе.")
        :hidden -> gettext("Запись для клиентов выключена в сохранённых настройках локации.")
        :unchecked ->
          if @show_performer,
            do: gettext("Проверьте услугу, исполнителя и дату, чтобы узнать, какое время увидит клиент."),
            else: gettext("Проверьте услугу и дату, чтобы узнать, какое время увидит клиент.")
        :failed -> gettext("Повторите проверку с теми же условиями.")
        :no_pair ->
          if @show_performer,
            do: gettext("Проверьте видимость услуги, назначение и участие исполнителя в онлайн-записи."),
            else: gettext("Проверьте видимость услуги и её включение в онлайн-запись.")
        :no_time ->
          if @show_performer,
            do: gettext("Для выбранной услуги и исполнителя попробуйте другую дату."),
            else: gettext("Для выбранной услуги попробуйте другую дату.")
      end}
    </p>
    <div :if={@state in [:ready, :unverified] && @check} class="booking-readiness-detail">
      <% selection = pair(@check) %>
      <p class="booking-checked-service" :if={selection}>
        <span>{selection.service}</span><span :if={@show_performer} class="work-hint"> · {selection.performer}</span>
      </p>
      <p :if={@check.result && @check.selection.day}>
        <strong>{display_date(@check.selection.day)} · {elem(@check.result, 1).time}</strong>
        <span class="work-hint">{gettext("по времени локации")}</span>
      </p>
      <p :if={@check.checked_at} class="work-hint">
        {gettext("Проверено %{moment}. Интервал не резервируется.", moment: @check.checked_at)}
      </p>
      <p :if={@state == :unverified} class="work-hint">{gettext("Перед публикацией проверьте условия оплаты для услуги.")}</p>
    </div>
    """
  end

  defp display_date(day) do
    case Date.from_iso8601(day) do
      {:ok, date} -> Calendar.strftime(date, "%d.%m.%Y")
      _ -> day
    end
  end

  attr(:page, :map, required: true)
  attr(:org, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:check, :map, required: true)
  attr(:viewer, :boolean, required: true)

  attr(:dirty, :boolean, default: false)

  def drawer(assigns) do
    %{
      check: %{selection: %{service: service_id}, options: options},
      branch: branch
    } = assigns

    assigns =
      assign(assigns,
        state: status(assigns.page, assigns.check),
        today: local_today(branch),
        services: option_list(options, :service_id, :service, gettext("Выберите услугу")),
        performers:
          options
          |> Enum.filter(&(&1.service_id == service_id))
          |> option_list(:performer_id, :performer, gettext("Выберите исполнителя"))
      )

    ~H"""
    <WorkplaceControls.editor_dialog
      id="booking-check-dialog"
      title={gettext("Проверить время онлайн-записи")}
      class="booking-check-drawer"
      close_event="close-booking-check"
      drawer={true}
      phx-hook="GroupSheet"
      data-return-focus="booking-check-trigger"
      data-return-focus-fallback="booking-readiness-title"
      data-initial-focus="booking-check-title"
    >
      <div class="booking-check-body">
        <header class="booking-check-heading">
          <h2 id="booking-check-title" tabindex="-1">{gettext("Проверить время онлайн-записи")}</h2>
          <p class="work-hint">{@branch.name}</p>
        </header>
        <div class="booking-check-content">
          <p class="work-hint">{gettext("Проверка использует сохранённую публичную страницу и время, доступное клиенту при онлайн-записи. Время ручной записи может отличаться.")}</p>
          <p :if={@dirty} class="work-hint">{gettext("Страница содержит несохранённые изменения. Чтобы перейти к настройкам, сначала закройте проверку.")}</p>
          <SaladUI.Card.card :if={@check.options == []} class="work-card admin-card admin-stack">
            <h3>{title(@state)}</h3>
            <.explanation state={@state} check={@check} show_performer={@org.mode != :master} />
            <.repair_links :if={!@dirty && @state == :no_pair} org={@org} branch={@branch} check={@check} viewer={@viewer} />
            <RitmicaWeb.WorkplaceControls.button :if={@state == :failed} type="button" variant="outline" phx-click="open-booking-check">
              {gettext("Повторить")}
            </RitmicaWeb.WorkplaceControls.button>
          </SaladUI.Card.card>
          <form :if={@check.options != []} id="booking-check-form" class="booking-check-form" phx-change="booking-check-change" phx-submit="booking-check-submit">
            <input type="hidden" name="check_id" value={@check.id} />
            <AdminFields.field id="booking-check-service" name="check[service]" label={gettext("Услуга")} type="select" value={@check.selection.service} options={@services} />
            <AdminFields.field :if={@org.mode != :master} id="booking-check-performer" name="check[performer]" label={gettext("Исполнитель")} type="select" value={@check.selection.performer} options={@performers} />
            <AdminFields.field id="booking-check-day" name="check[day]" label={gettext("Дата по времени локации")} type="date"
              min={Date.to_iso8601(@today)}
              value={@check.selection.day} required error={@check.date_error} />
            <div class="admin-actions">
              <RitmicaWeb.WorkplaceControls.button type="submit" variant="primary" disabled={!is_nil(@check.task) || is_nil(pair(@check))}>
                {gettext("Проверить время")}
              </RitmicaWeb.WorkplaceControls.button>
            </div>
          </form>
          <div :if={@check.options != []} id="booking-check-outcome" aria-live="polite" aria-busy={to_string(!is_nil(@check.task))}>
            <RitmicaWeb.Loading.region :if={@check.task} label={gettext("Проверяем время")} loading={true} type={:cards}>
              <span />
            </RitmicaWeb.Loading.region>
            <SaladUI.Card.card :if={!@check.task && @check.result} class="work-card admin-card admin-stack" id="booking-check-answer">
              <h3>{title(@state)}</h3>
              <.explanation state={@state} check={@check} show_performer={@org.mode != :master} />
              <div class="admin-actions">
                <RitmicaWeb.WorkplaceControls.action_link :if={@state == :ready} href={@page.url} target="_blank" rel="noopener" variant="outline">{gettext("Открыть ссылку")}</RitmicaWeb.WorkplaceControls.action_link>
                <.link :if={!@dirty && @state == :unverified && payment_path(@org, @branch)} navigate={payment_path(@org, @branch)} class="work-inline-link">
                  {gettext("Настройки предоплаты")}
                </.link>
                <.repair_links :if={!@dirty && @state in [:no_pair, :no_time]} org={@org} branch={@branch} check={@check} viewer={@viewer} />
              </div>
            </SaladUI.Card.card>
          </div>
        </div>
      </div>
    </WorkplaceControls.editor_dialog>
    """
  end

  defp option_list(options, id, label, placeholder) do
    [
      {placeholder, ""}
      | options
        |> Enum.uniq_by(&Map.fetch!(&1, id))
        |> Enum.map(&{Map.fetch!(&1, label), Map.fetch!(&1, id)})
    ]
  end

  defp payment_path(org, branch) do
    if Keyword.has_key?(FinanceNavigation.finance_sections(org), :checkout),
      do: StudioNavigation.path(org.id, "prepayment", branch.id)
  end

  attr(:org, :map, required: true)
  attr(:branch, :map, required: true)
  attr(:check, :any, required: true)
  attr(:viewer, :boolean, required: true)

  defp repair_links(assigns) do
    %{org: org, branch: branch, check: check, viewer: viewer} = assigns
    selection = check && check.selection
    service = selection && selection.service
    performer = selection && selection.performer
    day = selection && selection.day

    query =
      if check do
        %{
          "via" => "booking",
          "booking_service" => service,
          "booking_performer" => performer,
          "booking_day" => day,
          "booking_source" => if(viewer, do: "promotion", else: "settings")
        }
        |> Map.reject(fn {_, value} -> is_nil(value) end)
      else
        %{"via" => "booking", "booking_source" => if(viewer, do: "promotion", else: "settings")}
      end

    service_link =
      if Permissions.available?(org, :catalog) &&
           StudioNavigation.allowed_section?(org, "services", :settings) do
        StudioNavigation.path(
          org.id,
          "services",
          branch.id,
          if(service, do: Map.put(query, "service_info", service), else: query)
        )
      end

    staff_link =
      if org.mode != :master && StudioNavigation.allowed_section?(org, "team", :network_team) do
        NetworkWorkspace.path(
          org.id,
          :team,
          branch.id,
          if(performer, do: Map.put(query, "staff_info", "performer-#{performer}"), else: query)
        )
      end

    assigns =
      assign(assigns,
        service_link: service_link,
        staff_link: staff_link,
        service: service,
        performer: performer
      )

    ~H"""
    <div :if={@service_link || @staff_link} class="booking-repair-links">
      <.link :if={@service_link} navigate={@service_link} class="work-inline-link">
        {if @service, do: gettext("Открыть услугу"), else: gettext("Услуги")}
      </.link>
      <.link :if={@staff_link} navigate={@staff_link} class="work-inline-link">
        {if @performer, do: gettext("Открыть исполнителя"), else: gettext("Сотрудники")}
      </.link>
    </div>
    """
  end
end
