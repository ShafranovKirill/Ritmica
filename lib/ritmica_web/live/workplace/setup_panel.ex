defmodule RitmicaWeb.SetupPanel do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias RitmicaWeb.{AdminFields, PublicationNavigation, SetupNavigation}

  attr(:organization, :map, required: true)
  attr(:branches, :list, required: true)
  attr(:branch, :any, required: true)
  attr(:catalog, :any, required: true)
  attr(:time, :any, required: true)
  slot(:profile)

  def panel(assigns) do
    has_profile = assigns.profile != []
    %{organization: org, branch: branch, catalog: catalog, time: time} = assigns
    steps = steps(org.mode, not has_profile, branch, catalog, time)
    {key, _, _} = Enum.find(steps, {:journal, nil, false}, fn {_, _, done?} -> not done? end)

    next =
      if key != :profile do
        {label, action, facts} = next_action(key, org, catalog, time)
        %{label: label, path: SetupNavigation.target(org, branch, action, facts)}
      end

    assigns =
      assign(assigns,
        steps: steps,
        next: next,
        next_key: key,
        booking?: PublicationNavigation.enabled?(org),
        manually_ready?: not has_profile and not is_nil(time && time.date)
      )

    ~H"""
    <section id="setup-panel" class="setup-panel admin-stack" aria-label={gettext("Начало работы")}>
      <div class="setup-context">
        <div class="setup-context-name">
          <strong>{@organization.name}</strong>
          <span class="work-hint">{if @organization.mode == :master, do: gettext("Кабинет мастера"), else: gettext("Кабинет компании")}</span>
        </div>
        <.form :if={length(@branches) > 1} for={%{}} id="setup-location-form" phx-change="setup-location">
          <AdminFields.field type="select" id="setup-location-select" name="location" label={gettext("Локация")}
            options={Enum.map(@branches, &{&1.name, &1.id})} value={@branch && @branch.id} />
        </.form>
        <span :if={@branch && length(@branches) == 1 && @organization.mode == :pro} class="setup-location-name">{@branch.name}</span>
        <RitmicaWeb.WorkplaceControls.action_link :if={@branch && @organization.mode == :pro} id="setup-new-location"
          navigate={SetupNavigation.target(@organization, @branch, :location, %{})} variant="outline">
          {gettext("Добавить локацию")}
        </RitmicaWeb.WorkplaceControls.action_link>
      </div>
      <div class="setup-columns">
        <div class="setup-sequence">
          <SaladUI.Card.card :if={@next} class="work-card setup-next-card">
            <h2>{if @next_key == :journal, do: gettext("Можно работать"), else: gettext("Следующий шаг")}</h2>
            <p :if={@next_key == :assignment} class="work-hint">{gettext("Свяжите услугу и исполнителя в выбранной локации.")}</p>
            <p :if={@next_key == :time} class="work-hint">{gettext("Проверьте длительность услуги, рабочие интервалы и занятость.")}</p>
            <RitmicaWeb.WorkplaceControls.action_link id="setup-next" navigate={@next.path} variant="primary">{@next.label}</RitmicaWeb.WorkplaceControls.action_link>
          </SaladUI.Card.card>
          {render_slot(@profile)}
          <SaladUI.Card.card class="work-card setup-steps" aria-labelledby="setup-steps-title">
            <h2 id="setup-steps-title">{gettext("Шаги настройки")}</h2>
            <ol>
              <li :for={{key, label, complete?} <- @steps} id={"setup-step-#{key}"} data-complete={to_string(complete?)}
                aria-current={if key == @next_key, do: "step"}>
                <span class="setup-step-symbol" aria-hidden="true">
                  <span :if={complete?}>✓</span><span :if={!complete?} class="setup-step-dot"></span>
                </span>
                <span>{label}</span>
                <span class="setup-step-state">{if complete?, do: gettext("Готово"), else: if(key == @next_key, do: gettext("Сейчас"), else: gettext("Ожидает"))}</span>
              </li>
            </ol>
          </SaladUI.Card.card>
        </div>
        <div class="setup-results">
          <SaladUI.Card.card class="work-card setup-result" id="setup-manual-status" data-status={if @manually_ready?, do: "ready", else: "pending"}>
            <h2>{gettext("Ручная запись")}</h2>
            <p class="setup-result-summary">{if @manually_ready?, do: gettext("Есть подходящее время"), else: gettext("Подготовка")}</p>
            <p class="work-hint">
              <%= cond do %>
                <% @manually_ready? -> %>
                  {gettext("Найдено время на %{date} в ближайшие %{days} дней.", date: Calendar.strftime(@time.date, "%d.%m.%Y"), days: @time.days)}
                <% @time && @time.offer? -> %>
                  {gettext("За ближайшие %{days} дней не найдено подходящего времени или свободного места на занятии.", days: @time.days)}
                <% true -> %>
                  {gettext("Понадобятся место работы, назначенная услуга и время в расписании.")}
              <% end %>
            </p>
          </SaladUI.Card.card>
          <SaladUI.Card.card class="work-card setup-result" id="setup-public-status" data-status={if @booking?, do: "pending", else: "disabled"}>
            <h2>{gettext("Онлайн-запись")}</h2>
            <p class="setup-result-summary">{if @booking?, do: gettext("Нужна проверка"), else: gettext("Модуль отключён")}</p>
            <p class="work-hint">{cond do
              !@booking? -> gettext("Ручная запись доступна независимо от этого модуля.")
              !@branch -> gettext("После добавления локации проверьте её отдельный адрес.")
              true -> gettext("Проверьте адрес и возможность записи для этой локации.")
            end}</p>
            <.link :if={@booking? && @branch && @profile == []} navigate={SetupNavigation.target(@organization, @branch, :publication, %{})}
              class="work-inline-link">{gettext("Проверить онлайн-запись")}</.link>
          </SaladUI.Card.card>
          <SaladUI.Card.card class="work-card setup-result" id="setup-appearance">
            <h2>{gettext("Оформление")}</h2>
            <p class="work-hint">{gettext("Фото, описание и ориентиры можно добавить позже. Они не мешают начать ручную запись.")}</p>
            <.link :if={@branch && @profile == []} navigate={SetupNavigation.target(@organization, @branch, :appearance, %{})}
              class="work-inline-link">{gettext("Заполнить описание и фото")}</.link>
          </SaladUI.Card.card>
        </div>
      </div>
    </section>
    """
  end

  defp steps(:master, true, nil, _, _),
    do: [{:workspace, gettext("Место работы"), false}]

  defp steps(:master, profile?, _branch, catalog, time) do
    [
      {:profile, gettext("Профиль мастера"), profile?},
      {:service, gettext("Первая услуга"), not is_nil(catalog && catalog.service_id)},
      {:window, gettext("Окно в журнале"), !!(time && (time.window? or time.date))},
      {:time, gettext("Подходящее время"), not is_nil(time && time.date)}
    ]
  end

  defp steps(:pro, profile?, branch, catalog, time) do
    [
      {:profile, gettext("Данные компании"), profile?},
      {:location, gettext("Локация"), not is_nil(branch)},
      {:staff, gettext("Сотрудник в локации"), not is_nil(catalog && catalog.local_performer_id)},
      {:category, gettext("Категория услуги"),
       !!(catalog && (catalog.category? || catalog.local_service_id))},
      {:service, gettext("Услуга"), service_exists?(catalog)},
      {:assignment, gettext("Назначение услуги в локации"), !!(time && time.offer?)},
      {:time, gettext("Подходящая смена или занятие"), not is_nil(time && time.date)}
    ]
  end

  defp service_exists?(nil), do: false

  defp service_exists?(catalog),
    do: !!(catalog.shared_service_id || catalog.unified_service_id || catalog.local_service_id)

  defp next_action(:workspace, _, _, _),
    do: {gettext("Проверить настройки мастера"), :workspace, %{}}

  defp next_action(:location, _, _, _), do: {gettext("Создать локацию"), :location, %{}}

  defp next_action(:staff, _, %{performer_id: id} = catalog, _) when is_integer(id),
    do: {gettext("Назначить сотрудника в локацию"), :staff, catalog}

  defp next_action(:staff, _, catalog, _),
    do: {gettext("Добавить сотрудника"), :staff, catalog}

  defp next_action(:category, _, _, _), do: {gettext("Создать категорию"), :category, %{}}

  defp next_action(:service, _, _, _), do: {gettext("Добавить услугу"), :service, %{}}

  defp next_action(:assignment, _, catalog, _),
    do: {gettext("Настроить назначения"), :assignment, catalog}

  defp next_action(:window, _, _, _), do: {gettext("Открыть окно в журнале"), :window, %{}}

  defp next_action(:time, %{mode: :master}, _, _),
    do: {gettext("Проверить окно в журнале"), :window, %{}}

  defp next_action(:time, _, _, %{group_only?: true}),
    do: {gettext("Добавить групповое занятие"), :group, %{}}

  defp next_action(:time, _, _, time), do: {gettext("Настроить смену"), :shift, time}
  defp next_action(:journal, _, _, _), do: {gettext("Перейти в журнал"), :journal, %{}}
end
