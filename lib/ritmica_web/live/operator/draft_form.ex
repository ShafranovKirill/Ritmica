defmodule RitmicaWeb.OperatorLive.DraftForm do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  alias Ritmica.SiteAddresses

  def localized_contact_fields(),
    do: [
      {"contact_name", gettext("Ответственное лицо"), "text"},
      {"phone", gettext("Рабочий телефон"), "tel"},
      {"email", gettext("Почта"), "email"},
      {"position", gettext("Должность"), "text"},
      {"secondary_contact", gettext("Дополнительный контакт"), "text"},
      {"preferred_channel", gettext("Предпочтительный канал"), "select"},
      {"internal_note", gettext("Заметка"), "textarea"}
    ]

  def localized_cabinet_fields(),
    do: [
      {"owner_name", gettext("Имя владельца"), "text"},
      {"owner_email", gettext("Почта для входа"), "email"},
      {"branch_name", gettext("Название локации"), "text"},
      {"time_zone", gettext("Часовой пояс"), "text"},
      {"branch_address", gettext("Адрес"), "text"}
    ]

  def draft_values(draft, params) do
    case min(draft.step, 3) do
      1 ->
        Map.take(params, ["name" | field_names(localized_contact_fields())])

      2 ->
        Map.take(params, field_names(localized_cabinet_fields()))

      3 ->
        %{
          "blocks" => Map.get(params, "blocks", []),
          "subdomain" =>
            Map.get(
              params,
              "subdomain",
              draft.data["subdomain"] || SiteAddresses.suggest_subdomain(draft.data["name"])
            )
        }
    end
  end

  def initial_draft_values(%{step: step, organization_id: nil, data: data}) when step >= 3 do
    Map.put_new_lazy(data, "subdomain", fn -> SiteAddresses.suggest_subdomain(data["name"]) end)
  end

  def initial_draft_values(draft), do: draft.data

  def field_names(fields), do: Enum.map(fields, &elem(&1, 0))
end
