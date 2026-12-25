defmodule RitmicaWeb.SettingsOverview do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias RitmicaWeb.BranchSettingsNavigation

  attr(:org, :map, required: true)
  attr(:branch, :any, required: true)

  def overview(assigns) do
    assigns =
      assign(assigns, :groups, settings_groups(assigns.org, assigns.branch && assigns.branch.id))

    ~H"""
    <div class="settings-overview admin-stack">
      <nav class="studio-settings-grid settings-overview-grid" aria-label={gettext("Разделы настроек")}>
        <SaladUI.Card.card :for={{group, icon, links} <- @groups} class="work-card studio-settings-card settings-overview-card">
          <h2>
            <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor"
              stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
              <use href={"#ritmica-icon-" <> icon} />
            </svg>
            {group}
          </h2>
          <ul>
            <li :for={{key, label, target} <- links}>
              <% detail = link_detail(key, @org) %>
              <.link
                id={if key == :booking_settings, do: "booking-settings-page", else: "setting-#{key}"}
                navigate={target} aria-labelledby={"setting-#{key}-label"} aria-describedby={detail && "setting-#{key}-detail"}>
                <span id={"setting-#{key}-label"} class="settings-overview-link-label">{label}</span>
                <span :if={detail} id={"setting-#{key}-detail"} class="work-hint">{detail}</span>
              </.link>
            </li>
          </ul>
        </SaladUI.Card.card>
      </nav>
    </div>
    """
  end

  defp settings_groups(org, branch) do
    groups = BranchSettingsNavigation.groups(org, branch)

    if RitmicaWeb.SetupNavigation.visible?(org) do
      group = gettext("Компания")

      entry =
        {:owner_setup, gettext("Начало работы"), RitmicaWeb.SetupNavigation.path(org.id, branch)}

      Enum.map(groups, fn
        {^group, icon, links} -> {group, icon, [entry | links]}
        other -> other
      end)
    else
      groups
    end
  end

  defp link_detail(:owner_setup, _),
    do: gettext("Проверить настройки и продолжить с ближайшего шага")

  defp link_detail("branches", _),
    do: gettext("Адрес, контакты, описание и фото")

  defp link_detail("spaces", _),
    do: gettext("Кабинеты и залы в локации")

  defp link_detail(:network_profile, _),
    do: gettext("Название и контакты компании")

  defp link_detail(:network_branches, _),
    do: gettext("Список локаций компании")

  defp link_detail(:network_team, _),
    do: gettext("Команда компании и приглашения")

  defp link_detail(:network_roles, _),
    do: gettext("Что доступно сотрудникам")

  defp link_detail(:booking_settings, _),
    do: gettext("Ссылка, доступность и оформление страницы")

  defp link_detail(:online_availability, _),
    do: gettext("Шаг, горизонт и срок отмены записи")

  defp link_detail("languages", org) do
    case org[:booking_english] do
      true -> gettext("Русский и английский")
      false -> gettext("Английский выключен")
      nil -> gettext("Языки страницы для всей компании")
    end
  end

  defp link_detail(:notification_rules, _),
    do: gettext("SMS и другие сообщения о событиях записи")

  defp link_detail(:campaign_channels, _),
    do: gettext("SMS и другие каналы для кампаний")

  defp link_detail(:pass_types, _),
    do: gettext("Номиналы и условия абонементов")

  defp link_detail(:certificate_types, _),
    do: gettext("Номиналы и условия сертификатов")

  defp link_detail(:stores, _),
    do: gettext("Кассы и способы приёма оплаты")

  defp link_detail(:prepayment, _),
    do: gettext("Когда и сколько клиент платит заранее")

  defp link_detail(:network_payments, _),
    do: gettext("Условия возврата при отмене записи")

  defp link_detail(:connections, _),
    do: gettext("Подключения для учёта рекламы")

  defp link_detail(:audit, _),
    do: gettext("Кто и когда менял данные")

  defp link_detail(_, _), do: nil
end
