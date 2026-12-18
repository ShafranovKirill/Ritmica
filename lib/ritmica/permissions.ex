defmodule Ritmica.Permissions do
  @moduledoc "Staff capabilities within an organization's role and branch scope."

  use Gettext, backend: Ritmica.Gettext

  def staff_manager(%{role: role}) when role in [:owner, :admin], do: :ok
  def staff_manager(_), do: {:error, :forbidden}

  @organization ~w(network_reports network_customers network_records shared_entities manage_branches edit_organization)a
  def organization_actions, do: @organization

  @features [
    network_reports: gettext_noop("Просмотр сводной аналитики"),
    network_customers: gettext_noop("Просмотр клиентов компании"),
    network_records: gettext_noop("Просмотр реестра записей компании"),
    shared_entities: gettext_noop("Управление общими сущностями"),
    manage_branches: gettext_noop("Управление локациями"),
    edit_organization: gettext_noop("Изменение настроек компании"),
    edit_branch: gettext_noop("Изменять настройки локации"),
    network_catalog:
      gettext_noop("Управлять общим каталогом услуг при назначении на всю компанию"),
    catalog: gettext_noop("Каталог и сотрудники локации"),
    customers: gettext_noop("Просматривать клиентов"),
    create_customer: gettext_noop("Создавать клиентов"),
    edit_customer: gettext_noop("Редактировать клиентов"),
    consent: gettext_noop("Регистрировать согласия клиентов"),
    notes: gettext_noop("Просматривать заметки"),
    write_notes: gettext_noop("Добавлять заметки"),
    manage_notes: gettext_noop("Редактировать и удалять чужие заметки"),
    visit_comment: gettext_noop("Изменять комментарий к записи"),
    journal: gettext_noop("Журнал и карточки визитов"),
    book: gettext_noop("Создание записей"),
    reschedule: gettext_noop("Перенос записей"),
    transition: gettext_noop("Изменение статуса записи"),
    calendar: gettext_noop("Экспорт календаря"),
    schedule: gettext_noop("Рабочий график и доступное время"),
    groups: gettext_noop("Просматривать групповые занятия"),
    edit_groups: gettext_noop("Настраивать групповые занятия"),
    edit_own_windows: gettext_noop("Изменять собственные окна записи"),
    edit_schedule: gettext_noop("Изменять график работы"),
    attendance: gettext_noop("Посещаемость занятий"),
    bulk: gettext_noop("Снятие смен"),
    waitlist: gettext_noop("Лист ожидания и освободившиеся места"),
    payment_stores: gettext_noop("Настраивать магазины ЮKassa компании"),
    finance: gettext_noop("Платежи, абонементы и сертификаты"),
    crm: gettext_noop("CRM"),
    reports: gettext_noop("Отчёты"),
    personal_stats: gettext_noop("Своя статистика"),
    exchange: gettext_noop("Обмен данными"),
    notifications: gettext_noop("Служебные уведомления"),
    publication: gettext_noop("Онлайн-запись")
  ]
  @flags [
    view_contacts: gettext_noop("Просматривать контакты"),
    manage_notifications: gettext_noop("Настраивать служебные уведомления"),
    refund_payments: gettext_noop("Оформлять ручные возвраты"),
    cancel_in_bulk: gettext_noop("Снимать занятые смены и отменять занятия целиком")
  ]
  @keys Keyword.keys(@features)
  @admin_features @organization ++
                    [
                      :manage_notes,
                      :payment_stores,
                      :network_catalog,
                      :edit_branch,
                      :create_customer,
                      :edit_customer,
                      :bulk,
                      :waitlist,
                      :reports,
                      :exchange,
                      :notifications
                    ]
  @groups [
    {gettext_noop("Компания"), @organization},
    {gettext_noop("Запись и журнал"),
     ~w(journal book reschedule transition visit_comment waitlist publication)a},
    {gettext_noop("Клиенты и CRM"),
     ~w(customers create_customer edit_customer view_contacts consent notes write_notes manage_notes crm)a},
    {gettext_noop("Расписание и занятия"),
     ~w(schedule edit_schedule edit_own_windows groups edit_groups attendance bulk cancel_in_bulk calendar)a},
    {gettext_noop("Локации и каталог"), ~w(catalog network_catalog edit_branch)a},
    {gettext_noop("Финансы"), ~w(finance payment_stores refund_payments)a},
    {gettext_noop("Уведомления"), ~w(notifications manage_notifications)a},
    {gettext_noop("Отчёты и обмен данными"), ~w(reports personal_stats exchange)a}
  ]
  @own_actions ~w(member catalog customers notes write_notes journal book reschedule transition visit_comment calendar schedule edit_schedule edit_own_windows groups attendance personal_stats)a
  @editable_roles [:admin, :reception, :performer]
  @reception_grants ~w(journal book reschedule transition visit_comment waitlist publication customers create_customer edit_customer view_contacts consent notes write_notes catalog schedule groups attendance)a

  def editable_roles, do: @editable_roles

  def editable_roles(policies) do
    custom =
      for {"custom-" <> _ = key, %{"name" => name}} <- policies,
          not is_nil(base_role(key, policies)),
          is_binary(name),
          do: {String.downcase(name), key}

    @editable_roles ++ (custom |> Enum.sort() |> Enum.map(&elem(&1, 1)))
  end

  def custom_name("custom-" <> _ = key, policies), do: get_in(policies, [key, "name"])
  def custom_name(_, _), do: nil

  def profile(%{custom_role: "custom-" <> _ = key}), do: key
  def profile(%{role_profile: :reception}), do: :reception
  def profile(%{assigned_role: role}) when role in [:admin, :performer], do: role
  def profile(%{role: role}), do: role

  def data_scope(:owner, _policies), do: "branches"

  def data_scope(role, policies) do
    policy =
      if is_binary(role),
        do: get_in(policies, [role, "permissions"]),
        else: policies[to_string(role)]

    if base_role(role, policies) == :performer or (policy || %{})["data_scope"] == "own",
      do: "own",
      else: "branches"
  end

  def own_only?(%{role: :performer}), do: true

  def own_only?(member),
    do: data_scope(profile(member), Map.get(member, :role_policies, %{})) == "own"

  def scope_actions(role, scope) do
    groups = groups(role)

    if scope == "own" do
      for {title, items} <- groups,
          allowed = Keyword.take(items, [:view_contacts | @own_actions]),
          allowed != [],
          do: {title, allowed}
    else
      for {title, items} <- groups,
          allowed = Keyword.delete(items, :personal_stats),
          allowed != [],
          do: {title, allowed}
    end
  end

  def base_role(:reception), do: :admin
  def base_role(role), do: role

  def base_role("custom-" <> _ = key, policies) do
    case get_in(policies, [key, "base"]) do
      base when base in ["reception", "admin"] -> :admin
      "performer" -> :performer
      _ -> nil
    end
  end

  def base_role(role, _) when role in [:owner | @editable_roles], do: base_role(role)
  def base_role(_, _), do: nil

  def custom_key("custom-" <> _ = key), do: key
  def custom_key(_), do: nil

  def stored_profile(:reception), do: :reception
  def stored_profile(_), do: nil

  def groups(role) do
    labels = features(role) ++ flags(role)

    for {title, keys} <- @groups,
        items =
          for(key <- keys, Keyword.has_key?(labels, key), do: {key, Keyword.fetch!(labels, key)}),
        items != [],
        do: {title, items}
  end

  def features(:performer), do: Keyword.drop(@features, @admin_features)
  def features(role) when role in [:admin, :reception], do: @features

  def default?(_, :manage_notes), do: false
  def default?(_, :edit_own_windows), do: false
  def default?(_, :personal_stats), do: true
  def default?(:reception, key), do: key in @reception_grants

  def default?(role, key),
    do:
      Keyword.has_key?(features(role), key) and
        key not in @organization and key not in [:network_catalog, :edit_branch, :payment_stores]

  def checked?("custom-" <> _ = role, policies, key) do
    get_in(policies, [role, "permissions", to_string(key)]) == true
  end

  def checked?(role, policies, key),
    do: Map.get(Map.get(policies, to_string(role), %{}), to_string(key), default?(role, key))

  @doc false
  def for_action(member, policies, action) do
    effective = apply_flags(member, policies)
    # Only the membership passed to this operation receives the wider query scope.
    cond do
      action in [
        :network_reports,
        :network_customers,
        :network_records,
        :network_catalog,
        :shared_promotions,
        :shared_benefits,
        :manage_branches
      ] ->
        %{effective | organization_scope: true}

      action == :branch_settings and
          available?(effective, :manage_branches) ->
        %{effective | organization_scope: true}

      true ->
        effective
    end
  end

  def available?(member, key), do: allowed?(member, Map.get(member, :role_policies, %{}), key)
  def flags(role) when role in [:admin, :reception], do: @flags
  def flags(:performer), do: Keyword.take(@flags, [:view_contacts])
  def flags(_), do: []

  def allowed?(member, policies, :branch_settings),
    do: allowed?(member, policies, :edit_branch) or allowed?(member, policies, :manage_branches)

  def allowed?(member, policies, :network_catalog) do
    (allowed?(member, policies, :shared_entities) and allowed?(member, policies, :edit_branch) and
       allowed?(member, policies, :catalog)) or
      permitted?(member, policies, :network_catalog)
  end

  def allowed?(member, policies, :shared_promotions),
    do:
      allowed?(member, policies, :shared_entities) and allowed?(member, policies, :crm) and
        allowed?(member, policies, :edit_branch)

  def allowed?(member, policies, :shared_benefits),
    do:
      allowed?(member, policies, :shared_entities) and allowed?(member, policies, :finance) and
        allowed?(member, policies, :edit_branch)

  def allowed?(member, policies, action) do
    permitted?(member, policies, action) and
      case action do
        :network_reports -> permitted?(member, policies, :reports)
        :network_customers -> permitted?(member, policies, :customers)
        :network_records -> permitted?(member, policies, :journal)
        _ -> true
      end
  end

  defp permitted?(member, policies, action) do
    scope = data_scope(profile(member), policies)

    permitted_scope =
      if scope == "own", do: action in @own_actions, else: action != :personal_stats

    permitted_scope and role_allows?(member, policies, action)
  end

  defp role_allows?(%{custom_role: key} = member, policies, action) when is_binary(key) do
    base = Map.get(member, :assigned_role) || member.role

    base in [:admin, :performer] and base_role(key, policies) == base and
      allowed_for_role?(member, policies, action)
  end

  defp role_allows?(member, policies, action), do: allowed_for_role?(member, policies, action)

  defp allowed_for_role?(%{role: role}, _, :member), do: role in [:owner, :admin, :performer]
  defp allowed_for_role?(%{role: role}, _, :manage), do: role == :owner
  defp allowed_for_role?(%{role: :owner}, _, key), do: key in @keys

  defp allowed_for_role?(%{role: :performer}, _, key) when key in @admin_features, do: false

  defp allowed_for_role?(
         %{role: :admin, all_branches: true} = member,
         policies,
         :network_catalog
       ),
       do: checked?(profile(member), policies, :network_catalog)

  defp allowed_for_role?(_, _, :network_catalog), do: false

  defp allowed_for_role?(%{role: role} = member, policies, key)
       when role in [:admin, :performer] and key in @keys do
    checked?(profile(member), policies, key)
  end

  defp allowed_for_role?(_, _, _), do: false

  def apply_flags(member, policies) do
    role = profile(member)
    member = Map.put(member, :role_policies, policies)
    policy = Map.get(policies, to_string(role), %{})

    # Existing domain checks use the effective role. Keep the assigned role for
    # looking up its permissions and displaying its name in the workplace.
    member =
      if data_scope(role, policies) == "own" do
        member
        |> Map.put(:assigned_role, Map.get(member, :assigned_role) || member.role)
        |> Map.put(:role, :performer)
        |> Map.replace(:refund_payments, false)
        |> Map.replace(:cancel_in_bulk, false)
        |> Map.replace(:manage_notifications, false)
      else
        member
      end

    Enum.reduce(flags(member.role), member, fn {key, _}, acc ->
      if Map.has_key?(acc, key) and
           (is_binary(role) or role == :reception or Map.has_key?(policy, to_string(key))),
         do: Map.put(acc, key, checked?(role, policies, key)),
         else: acc
    end)
  end

  def valid?(role, policy) when role in @editable_roles and is_map(policy) do
    keys = Enum.map(features(role) ++ flags(role), fn {key, _} -> to_string(key) end)

    Enum.all?(policy, fn
      {"data_scope", scope} -> scope == "own" or (scope == "branches" and role != :performer)
      {key, value} -> key in keys and is_boolean(value)
    end)
  end

  def valid?(_, _), do: false
end
