defmodule RitmicaWeb.SettingsOverview do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  alias RitmicaWeb.{AdminFields, BranchSettingsNavigation, FilterBar}

  attr(:org, :map, required: true)
  attr(:branch, :any, required: true)
  attr(:query, :string, required: true)
  attr(:reset, :string, required: true)

  def overview(assigns) do
    tokens = assigns.query |> normalize() |> String.split()

    groups =
      for {group, icon, allowed} <-
            settings_groups(assigns.org, assigns.branch && assigns.branch.id),
          links = matching_links(allowed, group, tokens, assigns.org),
          links != [],
          do: {group, icon, links}

    assigns =
      assign(assigns,
        branch_label: branch_label(assigns.branch, assigns.org),
        groups: groups,
        count: Enum.sum(for {_, _, links} <- groups, do: length(links))
      )

    ~H"""
    <div class="settings-overview admin-stack">
      <p class="work-hint settings-overview-scope">
        <strong>{@org.name}</strong>
        <span :if={@branch_label}> · {@branch_label}</span>
      </p>
      <FilterBar.form id="settings-search" phx-change="search-settings" phx-submit="search-settings">
        <AdminFields.field id="settings-query" type="search" name="q" label={gettext("Поиск по настройкам")}
          placeholder={gettext("Например, где принимаю или SMS")} value={@query} maxlength="160" />
        <.link :if={@query != "" && @count > 0} patch={@reset} replace class="work-button work-outline">
          {gettext("Сбросить")}
        </.link>
      </FilterBar.form>
      <p :if={@query != "" && @count > 0} class="work-hint settings-overview-count" role="status">
        {gettext("Найдено разделов настроек: %{count}", count: @count)}
      </p>
      <FilterBar.empty :if={@count == 0} class="work-card" reset={@reset}>
        {gettext("Настройки не найдены. Попробуйте другое название.")}
      </FilterBar.empty>
      <nav :if={@count > 0} class="studio-settings-grid settings-overview-grid" aria-label={gettext("Разделы настроек")}>
        <SaladUI.Card.card :for={{group, icon, links} <- @groups} class="work-card studio-settings-card settings-overview-card">
          <h2>
            <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor"
              stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
              <use href={"#ritmica-icon-" <> icon} />
            </svg>
            {group}
          </h2>
          <.link :for={{key, label, target, detail} <- links}
            id={if key == :booking_settings, do: "booking-settings-page", else: "setting-#{key}"}
            navigate={target} aria-labelledby={"setting-#{key}-label"} aria-describedby={detail && "setting-#{key}-detail"}>
            <span id={"setting-#{key}-label"} class="settings-overview-link-label">{label}</span>
            <span :if={detail} id={"setting-#{key}-detail"} class="work-hint">{detail}</span>
          </.link>
        </SaladUI.Card.card>
      </nav>
    </div>
    """
  end

  defp matching_links(links, group, tokens, org) do
    for {key, label, target} <- links,
        {detail, terms} = link_info(key, org),
        index = normalize(Enum.join([group, label, terms], " ")),
        Enum.all?(tokens, &String.contains?(index, &1)),
        do: {key, label, target, detail}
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

  defp normalize(text), do: text |> String.downcase() |> String.replace("ё", "е")

  defp branch_label(%{name: name}, %{name: org}) when name != org,
    do: String.replace_prefix(name, org <> " · ", "")

  defp branch_label(_, _), do: nil

  defp link_info(:owner_setup, _),
    do:
      {gettext("Проверить настройки и продолжить с ближайшего шага"),
       gettext("запуск готовность настройка онбординг")}

  defp link_info("branches", _),
    do:
      {gettext("Адрес, контакты, описание и фото"),
       gettext("где принимаю место приёма карта телефон мастерская")}

  defp link_info("spaces", _),
    do: {gettext("Кабинеты и залы в локации"), gettext("кабинет зал площадка комната")}

  defp link_info(:network_profile, _),
    do: {gettext("Название и контакты компании"), gettext("организация бизнес реквизиты")}

  defp link_info(:network_branches, _),
    do: {gettext("Список локаций компании"), gettext("филиалы адреса")}

  defp link_info(:network_team, _),
    do: {gettext("Команда компании и приглашения"), gettext("пригласить персонал тренер мастер")}

  defp link_info(:network_roles, _),
    do: {gettext("Что доступно сотрудникам"), gettext("разрешения администратор исполнитель")}

  defp link_info(:booking_settings, _),
    do: {gettext("Ссылка, доступность и оформление страницы"), gettext("виджет публикация сайт")}

  defp link_info(:online_availability, _),
    do:
      {gettext("Шаг, горизонт и срок отмены записи"),
       gettext("доступность интервал время забронировать")}

  defp link_info("languages", org) do
    detail =
      case org[:booking_english] do
        true -> gettext("Русский и английский")
        false -> gettext("Английский выключен")
        nil -> gettext("Языки страницы для всей компании")
      end

    {detail, gettext("русский английский перевод")}
  end

  defp link_info(:notification_rules, _),
    do:
      {gettext("SMS и другие сообщения о событиях записи"),
       gettext("SMS смс напоминание подтверждение транзакционные")}

  defp link_info(:campaign_channels, _),
    do:
      {gettext("SMS и другие каналы для кампаний"),
       gettext("SMS смс маркетинг реклама массовая рассылка")}

  defp link_info(:pass_types, _),
    do: {gettext("Номиналы и условия абонементов"), gettext("пакет занятий")}

  defp link_info(:certificate_types, _),
    do: {gettext("Номиналы и условия сертификатов"), gettext("подарочная карта номинал")}

  defp link_info(:stores, _),
    do: {gettext("Кассы и способы приёма оплаты"), gettext("чек эквайринг провайдер")}

  defp link_info(:prepayment, _),
    do: {gettext("Когда и сколько клиент платит заранее"), gettext("депозит аванс")}

  defp link_info(:network_payments, _),
    do: {gettext("Условия возврата при отмене записи"), gettext("вернуть деньги отмена оплата")}

  defp link_info(:connections, _),
    do: {gettext("Подключения для учёта рекламы"), gettext("маркетинг атрибуция источник")}

  defp link_info(:audit, _),
    do: {gettext("Кто и когда менял данные"), gettext("аудит журнал действий")}

  defp link_info(_, _), do: {nil, ""}
end
