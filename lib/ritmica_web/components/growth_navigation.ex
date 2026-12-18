defmodule RitmicaWeb.GrowthNavigation do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  def localized_crm(),
    do: [
      categories: gettext("Категории"),
      segments: gettext("Сегменты"),
      funnel: gettext("Воронка"),
      loyalty: gettext("Персональные скидки"),
      bonuses: gettext("Бонусы клиентов"),
      campaigns: gettext("Кампании")
    ]

  defp localized_advertising(),
    do: [
      connections: gettext("Подключения"),
      sources: gettext("Источники и расходы"),
      conversions: gettext("Конверсии")
    ]

  def read_crm_sections(%{role: role, enabled_blocks: blocks} = org)
      when role in [:owner, :admin] do
    if :crm in blocks and Ritmica.Permissions.available?(org, :crm),
      do:
        Enum.reject(localized_crm(), &(role != :owner and elem(&1, 0) in [:loyalty, :campaigns])),
      else: []
  end

  def read_crm_sections(_), do: []

  def read_advertising_sections(%{role: :owner, enabled_blocks: blocks}) do
    if :advertising in blocks, do: localized_advertising(), else: []
  end

  def read_advertising_sections(_), do: []

  def crm_sections(org), do: read_crm_sections(org)
  def advertising_sections(org), do: read_advertising_sections(org)

  defp localized_stages(),
    do: [
      {gettext("Новый"), "new"},
      {gettext("Связались"), "contacted"},
      {gettext("Записан"), "booked"},
      {gettext("Удержан"), "retained"},
      {gettext("Потерян"), "lost"}
    ]

  defp localized_goals(),
    do: [
      {gettext("Запись подтверждена"), "confirmed"},
      {gettext("Визит завершён"), "completed"},
      {gettext("Отмена"), "cancelled"},
      {gettext("Неявка"), "no_show"}
    ]

  def stages, do: localized_stages()
  def goals, do: localized_goals()

  def path(org, section, branch, params \\ %{}) do
    area = if Keyword.has_key?(localized_crm(), section), do: "crm", else: "network/advertising"
    params = if branch, do: Map.put(params, "branch", branch), else: params
    base = "/panel/companies/#{org}/#{area}/#{section}"
    if map_size(params) == 0, do: base, else: base <> "?" <> URI.encode_query(params)
  end
end
