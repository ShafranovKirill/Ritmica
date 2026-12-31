defmodule RitmicaWeb.GrowthNavigation do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  alias RitmicaWeb.NavigationItems

  def localized_crm(),
    do: [
      {:categories, NavigationItems.label(:customer_categories)}
      | NavigationItems.labels(~w(segments funnel loyalty bonuses campaigns)a)
    ]

  defp localized_advertising(),
    do: [
      connections: gettext("Подключения"),
      sources: NavigationItems.label(:sources),
      conversions: NavigationItems.label(:conversions)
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

  def lifecycle_options do
    [
      {gettext("Новый"), "new"},
      {gettext("Записан"), "booked"},
      {gettext("Первичный"), "first"},
      {gettext("Повторный"), "repeat"},
      {gettext("Постоянный"), "regular"},
      {gettext("Уснувший"), "sleeping"},
      {gettext("Потерянный"), "lost"}
    ]
  end

  def lifecycle_label(nil), do: "—"

  def lifecycle_label(%{status: status, visits: visits, upcoming: upcoming}) do
    title = Enum.find_value(lifecycle_options(), fn {name, key} -> key == status && name end)
    reason = if upcoming, do: gettext("есть запись"), else: gettext("нет записи")

    gettext("%{title} · визитов %{visits}, %{reason}",
      title: title,
      visits: visits,
      reason: reason
    )
  end

  def lifecycle_hint do
    gettext(
      "Считаем визиты во всех доступных локациях. Без визитов — новый, с текущей или будущей записью — записан. Один визит — первичный, 2–4 — повторный, от 5 — постоянный. Если нет записи и с конца визита прошло больше 30 суток — уснувший, больше 90 — потерянный. Новая запись возвращает статус по числу визитов."
    )
  end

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
