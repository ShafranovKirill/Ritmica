defmodule RitmicaWeb.CounterpartyFields do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  import RitmicaWeb.AdminFields, only: [field: 1]

  attr(:values, :map, required: true)
  attr(:errors, :map, required: true)
  attr(:new, :boolean, default: false)
  attr(:section, :string, default: "data")
  attr(:cancel, :string, default: nil)

  def form(assigns) do
    ~H"""
    <form id="counterparty-form" phx-change="change-party" phx-submit="save-party" class="work-card admin-card admin-stack" novalidate>
      <h2>{if @section == "business", do: gettext("Бизнес-реквизиты"), else: gettext("Основные данные")}</h2>
      <%= if @section == "data" do %>
        <.field name="name" label={gettext("Имя в списке контрагентов")} value={@values["name"]} required error={@errors["name"]}/>
        <.field :if={@new} name="email" type="email" label={gettext("Почта для входа")} required value={@values["email"]} error={@errors["address"] || @errors["email"] || @errors["owner_email"]}/>
        <.field :if={@new} name="password" type="password" autocomplete="new-password" label={gettext("Начальный пароль (минимум 12 символов)")} required error={@errors["password"]}/>
        <div class="staff-editor-fields">
          <.field :for={{key,label} <- personal_fields()} name={key} label={label}
            type={if key == "phone", do: "tel", else: "text"} value={@values[key]} error={@errors[key]}/>
        </div>
      <% end %>
      <.field :if={@new || @section == "business"} name="owner_kind" type="select" label={gettext("Статус контрагента")} required
        value={@values["owner_kind"]} error={@errors["owner_kind"]} options={status_options()}/>
      <%= if @new do %>
        <.field :if={@values["owner_kind"] == "legal_entity"} name="legal_name" label={gettext("Название юридического лица")} required value={@values["legal_name"]} error={@errors["legal_name"]}/>
        <.field :if={@values["owner_kind"] == "legal_entity"} name="tax_id" label={gettext("ИНН")} required inputmode="numeric" value={@values["tax_id"]} error={field_error(@errors, "tax_id", @values["owner_kind"])}/>
      <% end %>
      <%= if @section == "business" do %>
        <div class="staff-editor-fields">
          <.field :for={{key,label} <- business_fields(@values["owner_kind"])} name={key} label={label}
            required={@values["owner_kind"] == "legal_entity" && key in ["legal_name", "tax_id"]}
            inputmode={if key in ~w(tax_id ogrnip ogrn kpp), do: "numeric", else: nil}
            value={@values[key]} error={field_error(@errors, key, @values["owner_kind"])}/>
          <.field :if={@values["owner_kind"] != "individual"} name="tax_regime" type="select" label={gettext("Система налогообложения")}
            options={tax_options(@values["owner_kind"])} value={@values["tax_regime"]} error={@errors["tax_regime"]}/>
          <.field :if={@values["owner_kind"] in ~w(sole_trader legal_entity) && @values["tax_regime"] != "professional_income"} name="vat_mode" type="select" label={gettext("НДС")}
            options={vat_options()} value={@values["vat_mode"]} error={@errors["vat_mode"]}/>
        </div>
        <RitmicaWeb.Disclosure.section id="counterparty-bank-edit" open={Enum.any?(bank_fields(), fn {key,_} -> @errors[key] end)}>
          <:title>{gettext("Банковские реквизиты")}</:title>
          <div class="admin-stack">
            <.field :for={{key,label} <- bank_fields()} name={key} label={label} inputmode={if key == "bank_name", do: nil, else: "numeric"}
              value={@values[key]} error={field_error(@errors, key, @values["owner_kind"])}/>
          </div>
        </RitmicaWeb.Disclosure.section>
      <% end %>
      <div class="admin-actions">
        <RitmicaWeb.WorkplaceControls.button type="submit" variant="primary">{gettext("Сохранить")}</RitmicaWeb.WorkplaceControls.button>
        <RitmicaWeb.WorkplaceControls.action_link :if={@cancel} patch={@cancel} variant="outline">{gettext("Отмена")}</RitmicaWeb.WorkplaceControls.action_link>
      </div>
    </form>
    """
  end

  attr(:party, :map, required: true)
  attr(:section, :string, required: true)

  def details(assigns) do
    ~H"""
    <SaladUI.Card.card :if={@section == "data"} class="work-card admin-card admin-stack">
      <.facts rows={[
        {gettext("Имя в списке контрагентов"), @party.name},
        {gettext("ФИО"), full_name(@party.profile)},
        {gettext("Почта для входа"), @party.email},
        {gettext("Личный телефон"), @party.profile.phone}
      ]}/>
    </SaladUI.Card.card>
    <SaladUI.Card.card :if={@section == "business"} class="work-card admin-card admin-stack">
      <.facts rows={business_rows(@party.profile)}/>
      <RitmicaWeb.Disclosure.section id="counterparty-bank-view">
        <:title>{gettext("Банковские реквизиты")}</:title>
        <.facts rows={Enum.map(bank_fields(), fn {key,label} -> {label, Map.get(@party.profile, String.to_existing_atom(key))} end)}/>
      </RitmicaWeb.Disclosure.section>
    </SaladUI.Card.card>
    """
  end

  attr(:rows, :list, required: true)

  defp facts(assigns) do
    ~H"""
    <dl class="operator-facts">
      <div :for={{label, value} <- @rows}>
        <dt>{label}</dt>
        <dd>{if value in [nil, ""], do: "—", else: value}</dd>
      </div>
    </dl>
    """
  end

  defp field_error(errors, key, kind) do
    if errors[key] == gettext("Проверьте формат и допустимое значение.") do
      case {key, kind} do
        {"tax_id", "legal_entity"} ->
          gettext("Введите 10 цифр ИНН.")

        {"tax_id", _} ->
          gettext("Введите 12 цифр ИНН.")

        {"ogrn", _} ->
          gettext("Введите 13 цифр ОГРН.")

        {"ogrnip", _} ->
          gettext("Введите 15 цифр ОГРНИП.")

        {"kpp", _} ->
          gettext("Введите КПП из 9 знаков.")

        {"bank_bik", _} ->
          gettext("Введите 9 цифр БИК.")

        {account, _} when account in ["settlement_account", "correspondent_account"] ->
          gettext("Введите 20 цифр номера счёта.")

        _ ->
          errors[key]
      end
    else
      errors[key]
    end
  end

  defp personal_fields do
    [
      {"director_last_name", gettext("Фамилия")},
      {"director_first_name", gettext("Имя")},
      {"director_patronymic", gettext("Отчество")},
      {"phone", gettext("Личный телефон")}
    ]
  end

  defp business_fields("legal_entity") do
    [
      {"legal_name", gettext("Название юридического лица")},
      {"tax_id", gettext("ИНН")},
      {"ogrn", gettext("ОГРН")},
      {"kpp", gettext("КПП")},
      {"registration_address", gettext("Юридический адрес")}
    ]
  end

  defp business_fields("sole_trader") do
    [
      {"legal_name", gettext("Наименование ИП")},
      {"tax_id", gettext("ИНН")},
      {"ogrnip", gettext("ОГРНИП")},
      {"registration_address", gettext("Адрес регистрации")}
    ]
  end

  defp business_fields(_), do: [{"tax_id", gettext("ИНН")}]

  defp bank_fields do
    [
      {"bank_name", gettext("Название банка")},
      {"bank_bik", gettext("БИК")},
      {"settlement_account", gettext("Расчётный счёт")},
      {"correspondent_account", gettext("Корреспондентский счёт")}
    ]
  end

  defp full_name(profile) do
    [profile.director_last_name, profile.director_first_name, profile.director_patronymic]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" ")
  end

  defp business_rows(profile) do
    [{gettext("Статус контрагента"), status(profile.owner_kind)}] ++
      Enum.map(business_fields(profile.owner_kind), fn {key, label} ->
        {label, Map.get(profile, String.to_existing_atom(key))}
      end) ++
      person_row(profile) ++ tax_rows(profile)
  end

  defp person_row(%{owner_kind: "legal_entity"} = profile),
    do: [{gettext("ФИО руководителя"), full_name(profile)}]

  defp person_row(%{owner_kind: "sole_trader"} = profile),
    do: [{gettext("ФИО предпринимателя"), full_name(profile)}]

  defp person_row(_), do: []

  defp tax_rows(%{owner_kind: "individual"}), do: []

  defp tax_rows(profile) do
    [
      {gettext("Система налогообложения"),
       option_label(tax_options(profile.owner_kind), profile.tax_regime)}
    ] ++
      if profile.owner_kind in ~w(sole_trader legal_entity) &&
           profile.tax_regime != "professional_income",
         do: [{gettext("НДС"), option_label(vat_options(), profile.vat_mode)}],
         else: []
  end

  def status(kind), do: option_label(status_options(), kind)

  defp option_label(options, value) do
    Enum.find_value(options, "—", fn {label, key} -> if key == value, do: label end)
  end

  defp status_options do
    [
      {gettext("Физлицо"), "individual"},
      {gettext("Самозанятый"), "self_employed"},
      {gettext("ИП"), "sole_trader"},
      {gettext("Юрлицо"), "legal_entity"}
    ]
  end

  def update_draft(previous, params) do
    values = Map.merge(previous, Map.drop(params, ["password", "_target"]))

    if Map.has_key?(params, "owner_kind") do
      kind = values["owner_kind"]
      regimes = tax_options(kind)

      regime =
        Enum.find_value(regimes, elem(hd(regimes), 1), fn {_, key} ->
          if key == values["tax_regime"], do: key
        end)

      Map.put(values, "tax_regime", regime)
    else
      values
    end
  end

  defp tax_options("self_employed"), do: [{gettext("НПД"), "professional_income"}]
  defp tax_options("individual"), do: [{gettext("Не указана"), ""}]

  defp tax_options(kind) do
    common = [
      {gettext("Не указана"), ""},
      {gettext("ОСНО"), "general"},
      {gettext("УСН"), "simplified"},
      {gettext("АУСН"), "automated_simplified"},
      {gettext("ЕСХН"), "agricultural"}
    ]

    if kind == "sole_trader",
      do: common ++ [{gettext("ПСН"), "patent"}, {gettext("НПД"), "professional_income"}],
      else: common
  end

  defp vat_options do
    [
      {gettext("Не указан"), ""},
      {gettext("Без НДС"), "no_vat"},
      {gettext("Основная ставка"), "standard"},
      {gettext("Пониженная ставка"), "reduced"}
    ]
  end
end
